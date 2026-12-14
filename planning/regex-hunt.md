# Regex engine bug hunt, December 2026

A hunt for regex engine bugs, using a differential fuzzer and targeted
probes of the backtracking control verbs. Each fix landed TODO-first: a
commit with the failing tests marked TODO, then the fix that removes the
markers. Every bug found so far also reproduces on blead.

## Branches

| Branch | Worktree | Base | Contents | Pushed tip | PR |
| --- | --- | --- | --- | --- | --- |
| `xperl/regex-hunt` | `topic/regex-hunt` | `xperl/main` ea57511b96 | All five fixes and this report | this commit | none |
| `yves/regex-then-verbs` | `topic/regex-then-verbs` | `perl5/blead` a7f799d501 | Bugs 1 to 3 | c96330e1b6 | GH #25214 |
| `yves/regex-commit-utf8-boundary` | same worktree | `perl5/blead` a7f799d501 | Bug 4 | eb686f483f | GH #25215 |
| `yves/regex-short-utf8-stclass` | same worktree | `perl5/blead` a7f799d501 | Bug 5 | 6c0da739d8 | GH #25216 |

The three `yves/` branches share one worktree, so only one can be
checked out at a time. They were pushed to Perl/perl5 under the same
names, track those branches, and were opened as pull requests against
blead on 2026-12-14. Their commit messages have no `Blead-port` markers.

The verb and (*COMMIT) branches each end with a perldelta commit. Bug 5
affects only DEBUGGING builds and has no entry. The entries sit at
different points of "Selected Bug Fixes", and the tests for bugs 4 and 5
sit next to related tests in pat_advanced.t, so that the three PRs and
blead ff3030c579 merge together without conflicts.

## Bugs

1. **(*PRUNE), (*SKIP) or (*COMMIT) caught by a branch.** When a pattern
   contains a (*THEN), every alternation is pushed as a yes state, and
   the no_final unwind from these verbs stopped at the most recent one,
   which then tried its next alternative. Inside a repeat this recursed
   until it ran out of memory: `"bzx" =~ /(?:b|(*PRUNE))+x(*THEN)/` dies on
   5.37.11 through blead, while 5.36 matched. Blead's dfb7efd509 removed
   the substring check for verbs, which exposes it on more inputs. This
   is GH #21755; its cases 6 and 8 now give the expected output. Rows
   added in 16d391e2e4 (PR #24712) recorded the bug and were corrected.

2. **(*THEN) caught by an alternation it follows.** A (*THEN) must go to
   the innermost alternation around it, and act like (*PRUNE) without
   one. An alternation the pattern had already left caught it instead.
   This fixes GH #17069, GH #21531 and GH #22193. A branch now remembers
   the failing CUTGROUP node and takes the (*THEN) only when the node lies
   in the alternative being tried. The work is done only for patterns
   with a (*THEN).

3. **(*THEN) inside a trie word.** `"abd" =~ /a(*THEN)bc|abd/` fails.
   2e64971a65 (5.13.x) stopped pushing TRIE_next as a yes state. This is
   GH #12737, open since 2013. The fix depends on bug 2: without the
   scoping fix, letting tries catch (*THEN) breaks an existing
   pat_advanced.t test whose expectation relied on tries ignoring it.

4. **/g boundary search after (*COMMIT) on a UTF-8 string.**
   `/\b(*COMMIT)/g` against an upgraded "a" finds a second match at the
   end. find_byclass() tries the end of the string after a boundary scan,
   and a UTF-8 scan stops on the end where a byte scan steps past it. The
   cutpoint was also read before the first regtry() had set it. Filed
   as GH #25212. Present from 5.29.10 to blead.

5. **Start class search with an end before its start.** regexec_flags()
   checks the length in bytes, then moves the end back by the minimum
   length in characters, which can land before the start in a UTF-8
   string. DEBUGGING builds abort on find_byclass()'s `s <= strend`
   assertion, added in a02324bb8a (5.43.4):
   `my $s = "x\x{212a}b"; pos($s) = 1; $s =~ /[ac].../g`. Filed as
   GH #25213.

## Related issues not addressed

- GH #11443: (*THEN) inside a conditional subpattern.
- GH #16645, GH #16629, GH #18897: verbs inside subroutine calls.
- GH #14980: (*COMMIT) with another verb to its right.
- GH #12853: inconsistent results with several (*PRUNE), (*SKIP) or
  (*COMMIT).
- Captures inside quantifiers differ between equivalent patterns. That
  is the territory of GH #20677 and was filtered out of the fuzzing.

## Validation

All runs used a threaded DEBUGGING build (`-Dusethreads -DDEBUGGING
-Doptimize='-g3 -ggdb3'`) and are listed with their scope.

| Date | Revision | Scope | Result |
| --- | --- | --- | --- |
| 2026-12-14 | `xperl/regex-hunt` ab76bb59f1 | test_reonly | PASS |
| 2026-12-14 | `xperl/regex-hunt`, code as ab76bb59f1 | full core suite (`make test_harness`) | PASS |
| 2026-12-14 | `yves/regex-then-verbs` 2af388918d | test_reonly | PASS |
| 2026-12-14 | `yves/regex-commit-utf8-boundary` faeffbd031 | test_reonly | PASS |
| 2026-12-14 | `yves/regex-short-utf8-stclass` 5a401d8ad6 | test_reonly | PASS |
| 2026-12-14 | `yves/regex-short-utf8-stclass` 5a401d8ad6 | full core suite | FAIL, threads stress only |
| 2026-12-14 | `yves/regex-commit-utf8-boundary` faeffbd031 | full core suite | FAIL, threads stress only |
| 2026-12-14 | `yves/regex-then-verbs` 2af388918d | full core suite | FAIL, threads stress only |

The three blead full runs failed only `dist/threads/t/stress_cv.t` and
`stress_string.t`, each in 8 of its 61 tests. Under the agent cap of
1.5 GiB of address space per process, `pthread_create` returns EAGAIN
partway through. Run with only the CPU cap on `yves/regex-then-verbs`,
both pass in full. The failures come from the cap, not the regex
changes, and the XPerl run passed them under the same cap.

Commit messages were edited after these runs without changing any
tree, so the revisions above are the reworded ones.

After those runs the blead branches gained their perldelta commits,
and the tests for bugs 4 and 5 moved within pat_advanced.t. At each
commit of the rebuilt branches, pat_advanced.t passed, with only the
new tests failing as TODO before each fix. The perldelta entries pass
podchecker and t/porting/podcheck.t.

At each TODO commit on the blead branches, the new tests failed as TODO
and nothing else failed.

The differential fuzzer compares equivalent renderings of a pattern, a
reference backtracking matcher and a trie-disabled compile. Its last
rounds on ab76bb59f1 found no differences across every mode.

Every bug has a ticket. Bugs 1 to 3 use their existing issues, and bugs
4 and 5 were filed as GH #25212 and GH #25213 on 2026-12-14 from the
texts in `planning/regex-hunt-issues/`, which follow the Perl5 issue
template. Their reproducers were checked on blead
cedb2a32e2, whose regex engine is the same as at a7f799d501.

## Remaining steps

1. Follow CI and review on GH #25214, GH #25215 and GH #25216, and check
   p5review once it covers them.
2. Land `xperl/regex-hunt` on `xperl/main`.
