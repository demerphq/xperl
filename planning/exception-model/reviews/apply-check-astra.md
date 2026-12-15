# Astra's check of the exception proposal at 25be21b727

I checked X1–X22 and the decision rows against `final.md` and its
Applied section. I agree with all three judgement calls.

- **X1.** An unmatched exit that propagates the original exception uses
  the saved first value. Explicit `rethrow` projects from the current
  roots. The snapshot belongs to the catch.
- **X8.** The severity test for contexts and wrappers works with the
  agreed walk, subject to the correction below.
- **X22.** §8.3 correctly names the public `Task::Group::shutdown`.
  It calls `_shutdown`, which holds the test (`Group.pm:155–178`).

Keep the agreed warning defaults and leave E21 open for Stevan.
The following points need fixes. Line numbers refer to the proposal
at the revision above.

## Rules that still give different answers

**X2, E17 (987–1003, 2164–80, 2437–46, 2579–89).** E17 still gives
every sibling a cancellation with a note. Apply the exception in §§5.5
and 8.3 to E17 too. Both paths reuse a protected winning primary,
including an interrupt or panic inside a closed subgroup. Limit the
identity change in both sections to an ordinary winner. Make the full
protection test available to `group-collateral-cancel` in the stage
plan. The note link and Interrupt alone cannot detect that subgroup.
Share the walk with `trap-internals`.

**X8 (§5.1, 605–06, §5.2, 678–97).** The walk sets the flag for every
wrapper payload. A free warning-severity wrapper beside an unrelated
fatal error would promote its warning child even though nothing
fatalized it. Set the flag only on a fatalizing edge and preserve an
inherited true flag, or rule out that wrapper at construction. Qualify
the context and wrapper rows with eligibility. In §8.7 (2248–54) count
ordinary visits once per node *and flag value*. One integer comparison
describes a single candidate and a core code. A single root can yield
many candidates.

**X4, E18 (274–81, 2036–38, 2126–41, 2457–58).** First await runs
hooks for a fresh stored rejection or cancellation. Both APIs also
accept an already delivered exception. On threaded 5.45.6 at
`a7eca9b923` I caught a string die, installed a counting `__DIE__`
hook, passed the canonical exception to `rejected` and to `cancel` on
a delayed task, then awaited each. Both catches got the original
reference and both hook counts were zero. Qualify §2.4 and E18.
Refer Await to the three cases in §7.8. In that table distinguish
deliberately throwing an already delivered value again from the first
delivery of a fresh derivative.

**X1, X3 (254–57, 1087–92, 1458–78, 2052–72).** Appending a carrier
changes projection only if it becomes the first top-level reference
carrier (`pp_ctl.c:5799–5837`). On the same build I appended Second's
carrier to First's exception and `die $ex` still delivered First.
Start both examples with no carrier. Require cleanup of both saved
values as well as candidates on every exit, including cancellation
during suspension. Under E21(b) protected fallthrough still propagates
the saved exception. Limit §7.8's loss of automatic propagation to
ordinary exceptions and its one-variable limitation to a projection
that lacks the canonical object. The no-rethrow result is in column
four of §6.6. Scope the five examples and §6.7's introduction to
handlers with traps. The plain catches keep their existing exits.

**X7, R3 (§6.5, 1331–67).** A default before a role or user-class
arm proves full coverage. Neither arm can take protected input. The
blanket exclusion from both warnings loses that proof. Exclude these
targets from the narrower advisory only (`final.md`, 263–72). Give
full coverage precedence and check protected eligibility before
inferring even partial coverage from ancestry.

**X7, X11, R1 (1133–52, 1220–34, 1766–69, 2220–23).** A registered
diagnostic thrown as a payload still has a code and can do a nominal
role. Its payload occurrence cannot match `is` because of the route.
Qualify the old-style package exclusion and §8.5's explanation. Limit
“both ways” to ordinary matching. Protected matching skips the payload
route even when the object also occurs as a diagnostic.

## Examples and staging

- **X3, X6, X22.** In `trap-flow.dot` send a default straight to its
  body. It binds no lexical and can run with no candidate. Align
  module resolution with “when its trap is reached” (§6.5, 1276)
  even on protected input. Regenerate the SVG. In §6.1 (1044–50)
  distinguish bareword syntax from deferred module resolution and
  runtime class tests. Show `find_condition` for binding a variable
  selector's match. `has_condition` returns a boolean. Include
  `conditions =>` in the §5.2 terms table.
- **X5.** Make completion of the F2 audit a release condition at
  2624. It remains open at 2940–43. Limit the projected-tree
  requirement at 1303–11 and 2618–20 to core diagnostic names so
  module names and user classes remain usable.
- **X11 (§5.4, 878–98).** Identify the class-aux description as the
  original MOP plan. Revision `1e7495f001` shares the iterator.
  Distinguish the required agreement of role consumers from the
  still-open decision about dispatch shapes.
- **X16 (§7.5, 1921–35).** Copy free warnings and annotations only to
  sides with selected occurrences. Otherwise a complete split can
  leave a warning-only remainder invalid under X12.
- **X20, E14 (§8.1, 2091).** Keep the sigilled example and fallback
  as a shape example. The D14 predicate in `b6682bd7a3` took an
  `XPerl::Exception` and called `has_diagnostic(CODE)`. It could
  never select the illustrated `My::Error` directly. Point migration
  advice to the raw query for those semantics or §6.1 for ordinary
  diagnostic handling.

I found no other application gaps. The planning test passed, the
links checked out and both revised SVGs matched Graphviz output.
The probes exercise existing delivery behaviour. Proposed traps and
explicit rethrow remain unimplemented.
