# Perl Repository Agent Directives

This file gives repository-wide instructions for coding agents working on
Perl core. Apply these directives to every task unless the user explicitly
asks for a different approach.

## Prime Directives

- Keep changes to existing code or infra small, incremental, and reviewable.
- Prefer self-contained commits that include code, tests, documentation, and
  generated-file updates required by the change.
- Keep test counts and routine validation results out of commit messages
  and pull request descriptions, as described under Commit messages.
- Stage a new file with `git add` as soon as you know it belongs in the
  change, and update `MANIFEST` or `MANIFEST.SKIP` at the same time. Checkouts
  are routinely cleaned with `git clean -dfx`, which deletes every untracked
  file, including files hidden by ignore and exclude rules.
- `planning/` holds working notes and is not shipped. Nothing outside it may
  read from it or point readers at it, and the build, regeneration, tests and
  tools must work without the directory. Tools may write reports into it when
  it exists. Keep tool inputs, shipped documentation and skill material in
  their own homes. `t/porting/planning.t` enforces this.
- Make changes to modules maintained on CPAN in their upstream module
  repository. Do not patch the bundled copies under `cpan/` as part of a
  Perl-core change.
- On XPerl branches, importing or updating a bundled CPAN module requires
  checking the corresponding `xperl-cpan-ports` entry for that exact release
  and the target XPerl version. Apply its applicable patches, or document
  equivalent fixes already present in core. Keep new compatibility fixes
  synchronized between the bundled source and the ports registry, including
  regression coverage and patch digests. Record core customizations in
  `Porting/Maintainers.pl` and regenerate `t/porting/customized.dat`.
  From the ports checkout, run `bin/check-bundled --core /path/to/xperl`
  with the target interpreter to check applicable registered patches.
- On XPerl branches, separate fixes to inherited Perl blead code from fixes
  to XPerl-specific changes. Keep generic fixes and portable tests in commits
  suitable for blead, without mixing in XPerl syntax, functionality, or API
  adaptations. Use `Blead-port: suitable` for corrections that can be
  proposed as ordinary Perl5 patches. Use `Blead-port: proposal` for portable
  interface work that needs upstream design agreement before a port.
  Explain the upstream applicability. Testing on blead and resolving
  migration conflicts can be a separate follow-up. Neither marker claims
  blead validation. Do not add these markers to commits made on blead or
  a blead-based feature branch. Determine whether a branch is XPerl from its
  codebase, not the checkout directory or branch name.
- Add or update tests for behavior changes, bug fixes, generated-file checks,
  and regression-sensitive refactors.
- Keep test output clean. A test run must not print warnings or other
  stray text between the harness result lines, even when every test
  passes. Treat any such output as a bug, usually a missing
  `$SIG{__WARN__}` capture or a test that leaks state into a later one.
  Fix it as soon as you see it, including output that predates your
  change.
- Update documentation when behavior, APIs, diagnostics, build behavior,
  release process, or contributor workflow changes.
- Consider whether `pod/perldelta.pod` needs an entry for user-visible,
  downstream-visible, release-note-worthy, or maintainer-relevant changes.
- Preserve portability. Check platform READMEs, `hints/`, `Cross/`, EBCDIC,
  locale, threads, multiplicity, and non-Unix assumptions when relevant.
- Prefer existing Perl core patterns, helper macros, regeneration targets, and
  porting tools over new local conventions.
- Do not change shared porting, build, test, regeneration, or other generic
  infrastructure merely to accommodate a specific feature or distribution.
  Such changes require the user's explicit authorization.
- Do not hand-edit generated files without also identifying and running the
  generator, or documenting why regeneration is not appropriate.
- Keep public API, binary compatibility, and XS/embedding compatibility in mind
  for C and header changes.
- Add every new distribution file to `MANIFEST` with a short description, then
  run `make manisort`.
- Use focused validation first, then broaden. `make test_porting` is a good
  broad check for documentation, metadata, generated-file, and policy changes;
  for preliminary screening, `TEST_JOBS=N make -jN test_porting` is a
  reasonable parallel form.
- During sustained development, periodically regenerate, configure and build
  from clean build products, then run the complete core and Porting suites.
  Use these checkpoints after substantial integration and before wrapping up
  a large series. Focused tests must not become the only validation.
- Record the date, revision, configuration and scope of broad validation in
  the project plan or work report. Distinguish subsystem runs from complete
  core and Porting runs when reporting results.
- Use code archaeology when it helps explain bug reports, surprising behavior,
  compatibility constraints, or old design choices.

## Implementation language and dogfooding

Do not add Python scripts, embedded Python, or Python dependencies to the
Perl project. Write project tooling in Perl. Replace existing project Python
tools with Perl when working on them.

Use the interpreter being developed for agent work wherever practical. In a
built checkout, run scripts and one-liners with `./perl -Ilib` so we exercise
the target branch's interpreter. Occasional external helpers are acceptable
when they save substantial hassle, but do not save Python in the project or
introduce it as a project dependency. Keep any exceptional scratch helpers
outside the source tree.

On XPerl branches, use XPerl's own language and library features when they
fit the task. Check existing framework APIs before adding subsystem wrappers.
Use canonical exception objects and diagnostic queries, and use XBench and
XStats for benchmark sampling and analysis. If an API cannot express a real
requirement, improve the shared framework in a focused change.

## Project and upstream boundaries

This working repository holds branches for two distinct projects, Perl5 and
its sister fork XPerl. A checkout directory does not identify the project.
Before editing, identify the target from the user's request, branch ancestry,
codebase, and configured remotes. Verify the branch's upstream and intended
push destination. Do not infer the destination from the directory name.

### Upstreams and branch ancestry

This workspace uses these remotes for the upstream repositories:

- `xperl`: [XPerl](https://github.com/demerphq/xperl), whose main branch is
  `xperl/main`. Its remote-tracking ref is `xperl/xperl/main`.
- `perl5`: [Perl5](https://github.com/Perl/perl5), whose main branch is
  `blead`. Its remote-tracking ref is `perl5/blead`.

XPerl is a fork of Perl5. Its `xperl/main` branch is currently rebased
regularly onto Perl5's `blead`, so the common ancestor changes as upstream
work is incorporated. Recompute that ancestor for the refs under analysis
rather than relying on an old fork-point commit or rewritten commit IDs.

Keeping both repositories as remotes in the same local repository makes
these comparisons easier. The remote configuration is shared by all
worktrees of this Git repository. Remote names are local aliases, not
project identities, so verify their URLs and tracking refs in other clones.

When investigating an XPerl change or failure, identify the current common
ancestor with the intended Perl5 baseline. For example, using the verified
Perl5 remote-tracking ref and local XPerl branch:

```sh
git remote -v
git merge-base perl5/blead xperl/main
git log --oneline perl5/blead..xperl/main
git diff perl5/blead...xperl/main -- path/to/file
```

Fetch the relevant remote when the comparison requires current upstream
state. Substitute the branch or commit being investigated for `xperl/main`.
The three-dot diff starts at the common ancestor and shows the XPerl changes
since that point. A direct diff between branch tips can also include Perl5
changes that XPerl has not incorporated yet.

Use this ancestry to distinguish inherited core code from changes made on
the fork and to narrow blame, history searches, and regression analysis.
For a feature branch, inspect its changes relative to `xperl/main` as well.
A file changed by XPerl does not by itself establish that XPerl caused a
bug. Check the relevant code and, where practical, reproduce on Perl5
`blead` before classifying a failure as inherited or fork-specific.

### Branch names and push destinations

XPerl branches are named `xperl/<topic>` and are pushed only to the `xperl`
remote. Never push `xperl/main` or any other XPerl branch to the `perl5`
remote. Perl5 branches may be mirrored to the `xperl` repository, but XPerl
branches are never mirrored to Perl5.

Port an XPerl fix to Perl5 in a separate worktree started from the commit
`perl5/blead` names, on a branch named after its contributor, such as
`yves/<topic>`. Adapt the change there as described below, and push it only
to the Perl5 destination intended for review.

Write the topic in lower case with hyphens between words, starting with the
area where that helps, as in `yves/regex-split-gofs`. Do not use
underscores. Leave existing branches with other names as they are, since
renaming the branch behind an open pull request disrupts it.

### Rules for each project

Shared rules, including Perl tooling, readable code, and explanatory commit
messages, apply to both projects. Project-specific rules apply only to their
own branches:

- Perl5 branches target Perl5 upstream and follow Perl5's features, APIs,
  compatibility requirements, and contributor workflow. Keep their patches,
  comments, tests, documentation, commit messages, and PR descriptions free
  of XPerl references and dependencies. Do not apply XPerl-specific skills or
  conventions to Perl5 work.
- XPerl branches target XPerl upstream and use XPerl's interpreter, features,
  APIs, and applicable skills. Keep changes suitable for Perl5 separable
  from changes to fork-specific behavior, as described above.

When moving a change between projects, review and adapt it for the receiving
project. Recheck its wording, dependencies, tests, and upstream destination.
Do not treat a backport or forward port as a change of project identity for
the original branch.

### Landing work on `xperl/main`

`xperl/main` keeps a linear history because it is regularly rebased onto
`blead`. Land a feature branch by rebasing it onto the current `xperl/main`
and fast-forwarding. Do not create a merge commit. Land independent fixes
first, so the feature series sits on top of them. Before rewriting a branch
that someone has reviewed or validated, keep its tip on a `backup/` ref.

A rebase gives every commit a new ID, so an earlier checkpoint no longer
names the revision being landed. Compare the trees of the validated and the
landed revisions. When they differ only in documentation, report that
explicitly. Validate the landed revision again when code differs, and
before declaring a large integration finished.

## Commit messages

The reviewer has the diff. Supply the context and reasoning it cannot show.
Explain why the patch exists, what larger work it belongs to, and why the
approach was chosen when that matters. Describe the edits only at the
highest level. Do not narrate the diff or list its implementation details.
A small patch usually needs only a short paragraph.

Write plainly, developer to developer. Prefer natural sentences over dense
terminology, lists, and repeated colons or semicolons. Review the prose
separately for accuracy, purpose, and voice.

Passing tests are expected. Never put test-related counts in commit
messages, including counts of tests, test cases, subtests, assertions,
checks, or test files, whether written as digits or words. Leave out routine
validation such as passing suites, successful builds, syntax checks, and
clean diff checks. Put those results in the work report, not in the PR
description, where CI already shows what ran. Mention tests or coverage
only when that helps explain the problem, a compatibility constraint, or a
notable limit of the patch. A PR description may say briefly that new
tests were added.

A pull request description follows the same rules as a commit body. It
states what the patch is for and why this approach was chosen, then calls
out only the notable details of what changed. Keep it short and factual,
and do not restate what the diff, the commit list or CI already show.

The writing skills in `perl_core_skillz/writing_agents/` describe this style
in more detail, including voices for Perl5 and other upstream projects.

Compose messages with `git-compose-commit`. Use its structured paragraphs,
details, lists, tables, or footers when they help tell the narrative, rather
than forcing every message into the same format. Do not use structure to
turn the explanation into a change inventory. If the tool is unavailable,
tell the user instead of silently substituting `git commit -m`.

## Code readability

Write readable code in every language, including scripts and one-liners
saved as project tools. Separate logical sections and distinct thoughts
with whitespace. Avoid dense walls of statements or compressed expressions
that make control flow difficult to follow. Use section comments or line
ending comments where they explain purpose, constraints, or a surprising
step. A comment should add the reason, assumption, or constraint missing
from the code. Do not add comments that merely repeat the code.

## Comment and commit quality

High-quality comments and commit messages are a requirement. Before
finalizing either, review the text against the applicable writing rules.
Check technical accuracy, clarity, purpose, outcome, and project identity.
Remove unsupported claims, redundant wording, and unnecessary detail.

For subtle, consequential, or uncertain explanations, obtain a second
review from a more capable agent or a human when needed. Give the reviewer
the relevant code and rules. Resolve substantive concerns before treating
the text as ready. Do not substitute a claim of review for an actual review.

## Agent Skills

Repository-specific skill files live in `.agents/skills/`. Read the relevant
skill before editing the associated subsystem.

This is the canonical skill tree. From the sibling `perl_core_skillz`
repository, run `./sync-agent-skills --check` to verify its legacy mirror, or
use `./sync-agent-skills --sync` to update it. Use `--from-mirror` to restore
the guidance and skill tree to a Perl branch which does not contain them.

Generic skills are mirrored under `perl_agents/skills/`. Skills named
`xperl-*` apply only to XPerl and are mirrored under `xperl_agents/skills/`.
Use `--xperl` with the synchronizer to include those skills. Omit it when
restoring guidance for an ordinary Perl checkout.

## Tmux activity status

When working in the user's tmux session, follow
`.agents/skills/tmux-agent-status/SKILL.md`. Keep the tab colour and terminal
title symbol current for the whole agent team. Amber input waits take
priority over the five-operation cyan/green activity indicator.

Close temporary tmux windows you create once their jobs have finished and
the windows are no longer needed. Sub-agents must clean up their own
temporary windows too. Do not close windows owned by the user or another
agent.

## Core API design

When adding experimental core functionality, prefer a builtin function over a
new keyword whenever ordinary function-call syntax is sufficient. Reserve
keywords for constructs that require parser or compiler context. When a
feature needs both special syntax and associated callable builtins, provide a
small wrapper pragma that enables the feature and imports the builtins
together; keep the underlying feature and builtin mechanisms independently
usable.

## XPerl implementation classes

On XPerl branches, prefer descriptive class and package names without a
leading underscore. Document implementation classes when that helps someone
debug the system. Explain their purpose, ownership and important operations,
and state that direct use is unsupported, the interface is unstable, and
there are no backward-compatibility guarantees. Private helper subs may use
a leading underscore. Do not rename upstream CPAN classes to follow this
convention.

## XPerl exception handling

On XPerl branches, integrate new errors and warnings with the existing
structured exception framework. Use `XPerl::Diagnostic` subclasses in the
appropriate hierarchy and deliver them in a canonical `XPerl::Exception`.
Do not introduce standalone blessed error objects or a parallel exception
hierarchy for a feature or library.

Before adding an error path, read the `xperl-structured-exceptions` and
`xperl-structured-diagnostics` skills. Reuse existing diagnostic definitions
and construction helpers. New conditions need catalog entries with named,
typed parameters. Keep message templates in the catalog. If a suitable
construction or propagation helper is missing, extend the framework rather
than assembling its private object layout at the call site.

Use `find_diagnostic($code, %params)` and `has_diagnostic` when inspecting a
known condition. Use `diagnostics` for a depth-first view of the diagnostic
graph; `contents` contains only immediate children. In framework-owned
failure paths, inspect the canonical `${^ERROR_OBJ}` rather than adding an
unnecessary fallback to the legacy `$@` projection.

Preserve the original diagnostics, source locations and captured stack when
propagating a failure. Do not stringify the exception and reconstruct it from
that text. When several operations share a cause, give each operation its
own context without changing an exception another operation has observed.
Keep OS errors, resolver codes and partial progress as diagnostic parameters.

Edit core diagnostics under `diag/definitions/` and their translations
under `diag/languages/`. See `diag/README.pod` for the JSON layout.
Regeneration overwrites the data in `diag_conf.pl` and `diag_op_conf.pl`.
Use `XPerl::Diagnostic::Catalog` for module-owned conditions. Run
`perl regen/diag.pl` after core catalog changes to rebuild the assembled
catalogs, core tables and language packs.
Refresh the saved class registry with `regen/diag_mapping.pl` when
class definitions change. Keep the public module catalog's reserved-namespace
checks. Test canonical delivery, hooks and
structured inspection as well as the readable message. Preserve the existing
compatibility behavior for references explicitly thrown by user code.

These requirements are specific to XPerl. Do not impose its exception APIs
on Perl5 branches or portable upstream CPAN code.

## Companion instructions

`CLAUDE.md` is a concise pointer to this file and should not contain new
guidance; `AGENTS.md` contains the full repository guidance and is the place
to make changes.
