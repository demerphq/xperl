# `dispatch`/`on` open and deferred work

The feature is on main and documented in `pod/perldispatchon.pod` and
`pod/perldispatchontut.pod`. This note lists only the decisions and work
that remain. When semantics change, update perldispatchon, perlsyn,
perldiag, B::Deparse and the regeneration inputs together.

## Open decisions

### Tail capture copying versus aliasing

Tail bindings copy element values rather than alias the source slots.
References keep their referent identity, and aggregates are not
deep-copied. perldispatchon documents this as current behavior. Decide
whether tail bindings should keep copying or alias instead before the API
is treated as settled.

A related choice is retention versus snapshotting for scalars observed by
constraints. The runtime retains the original SV until publication, so a
callback that assigns to it in place changes the published value. It does
not freeze the observed value. This is separate from aliasing the final pad
scalar, because publication still copies into that scalar.

### Nested open-array searches commit locally

When an inner open-array search finds a candidate and a later part of the
outer shape fails, the matcher does not retry the inner search with the
next candidate. The original reproducer reused a capture name and is now
rejected at compile time:

```perl
dispatch ([[1, 2], 2]) {
    on ([[..., $x, ...], $x]) { say "hit:$x" }
    on (_)                   { say 'miss' }
}
```

Reassess with legal shapes, such as an inner capture checked by a guard or
a later pin. If local commitment is intended, document and test it. If the
whole shape should search for a satisfying combination, nested candidate
retry needs implementation work.

### Role membership in class shapes

Class shapes use Perl's `isa`, so subclasses match. Decide whether a class
shape should also match an object whose class composes a named role.

### Debugger integration

No debugger test exercises dispatch/on, and the same gap applies to
generators, callable iterators and lexical namespaces. The debugger must set
and hit breakpoints, step into and over clause code, report the correct
file and line, unwind through exceptions, and show the active lexicals
without exposing transient matcher state. Add debugger tests for dispatch
subjects, captures, guards and clause bodies, and run them on threaded and
non-threaded builds.

## Deferred: dispatch optimization

### Strategy selection thresholds

The automatic policy in `S_dispatch_on_strategy` (pp_ctl.c) uses linear
probing below 16 constant clauses and binary search from 16 up. The
threshold is provisional. Tune it by scalar domain, clause count (2 to at
least 2048), hit position, misses below, above and inside the range, string
length, and threaded versus non-threaded and debugging versus production
builds. Compare against `if`/`elsif` chains and the unoptimized dispatch.
Record build configuration, compiler, CPU and the exact command.

Numeric constants use typed arrays in every mode. The `hv` mode of
`PERL_CONST_DISPATCH_STRATEGY` now selects binary search for them, and
string constants use an HV in every enabled mode. As a result, `1` and `1.0`
match the same clauses whichever strategy is selected.
`t/comp/dispatch_on_review.t` runs its literal cases under each strategy;
add `1.0` against `1` there before tuning the thresholds.

### Conditional-tree lowering

Not implemented. For small pure constant dispatches with no guards,
generate an ordinary conditional optree when it beats the dispatch
machinery. It must preserve typed constant semantics, first-clause
behavior after duplicate handling, default placement (including a default
in the middle), miss behavior, result context, labels and loop control, and
one-time subject fetching. B::Deparse should show the conditional form.
The subject temporary must not collide with names used in the clauses and
must live across the whole conditional. Do not lower dispatches with
dynamic patterns, captures, pins or guards. Provide a development switch to
disable lowering for comparison tests.

## Deferred: additional pattern forms

These need grammar, binding, rollback, context, error and optimizer rules
before implementation:

- alternatives;
- ranges as pattern syntax (a predicate such as `Between` covers some uses);
- optional fields;
- richer array slurps and multiple variable-length captures;
- user-defined pattern protocols;
- signature and function-head dispatch;
- expression-valued or arrow-form clauses;
- richer structural operators in concatenation shapes, numeric coercion
  there, and regex fragments inside a concatenation.

Unsupported forms must keep throwing rather than falling back to ordinary
Perl evaluation.

### Call arguments in patterns

Predicate calls accept constant or pinned arguments (perldispatchon
"Predicate calls"). Arbitrary expression arguments, and arguments to
ordinary computed calls that are not predicates, remain rejected with
`unsupported dispatch pattern call`.

The pattern optree is kept in `dispatch_pattern_aux` and interpreted as a
restricted data-shape language, never executed. An argument such as
`$x + 1` therefore has no runtime path inside the matcher. If expression
arguments are added, the proposed semantics are:

- each argument is ordinary Perl code evaluated in scalar context;
- existing lexicals and pins may be referenced, but bindings from the
  enclosing shape are not available before the match succeeds;
- arguments are evaluated once when the clause is tried, not again for each
  open-search candidate;
- exceptions from arguments or the called function propagate normally;
- side effects are allowed and documented;
- unsupported operators outside call arguments remain errors.

The implementation would extract each argument subtree while the parser
and pad are still active, compile it into an independently owned evaluator
such as a CV, and leave an inert placeholder in the retained pattern. The
retained tree must never point at a subtree that has moved to another
owner. Audit `Perl_dispatch_pattern_free`, optree destruction order,
threaded cloning, closure lifetime, and exceptions during argument
compilation and evaluation.
