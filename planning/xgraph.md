# XGraph: remaining integration work

XGraph ships in `dist/XGraph`. Its POD documents the API, the error codes
and the current thread behavior. This note keeps the work left after the
core import and the ownership design that the thread work must follow.

## Structured errors and generator integration

The distribution is registered in core (`MANIFEST`,
`Porting/Maintainers.pl`, perldelta), so the import itself is done. Two
parts of the original import phase remain:

- Errors still use plain `croak` with an `XPERL.GRAPH.*` code prefix in
  the message, from both the XS and C sources and `lib/XGraph.pm` and
  `lib/XGraph/IO/DOT.pm`. Bind them to catalog diagnostics delivered in an
  `XPerl::Exception`, with typed parameters instead of message text. The
  codes and conditions listed under ERRORS in the POD are the starting
  point. Two codes from the design, `THREAD_CLONE_REQUIRES_FROZEN` and
  `ALLOCATION_FAILED`, are not raised yet. Tests must inspect the
  diagnostic, never parse the message. The construction path for XS
  extensions is an open item in
  [perl-core-structured-errors.md](perl-core-structured-errors.md).
- Add generator integration tests against the target XPerl. The cursor is
  an XS object behind a Perl closure, not a generator, and the POD says
  generator integration is not implemented yet.

## Ithread frozen-store sharing

All graph, vertex-view and cursor classes still use `CLONE_SKIP`. Replace
it on the graph class with the magic duplication hook described below,
shared store allocation, thread-safe store lifetime, frozen-store sharing,
and unavailable child handles for inherited mutable graphs.

Exit condition: focused threaded DEBUGGING, destruction, failure-injection
and leak tests establish the ownership design. Update the THREADS AND CORE
INTEGRATION section of the POD and `t/92-threads.t`, which currently tests
`CLONE_SKIP`.

## Final validation

Complete the integration documentation and run focused, porting and broad
core tests. Record unavailable platform and sanitizer coverage.

## Ownership, freezing, threads, and cloning

The interpreter-local graph handle has one clear owner. `DESTROY` is
idempotent and tolerates partially constructed handles. It detaches native
records before releasing the store or decrementing any SV that can run
magic, `DESTROY`, or reenter XGraph.

`freeze` completes only after every pending mutation is committed. It then
marks the store immutable with release semantics. There is no `thaw` and no
copy-on-write mutation. After freeze, all public mutation methods fail with
`XPERL.GRAPH.FROZEN`, including rename, deletion, label declaration and
graph option changes. Read methods must not write lazy caches, counters or
other state into the shared store.

Thread support replaces `CLONE_SKIP` with extension magic carrying `MGf_DUP`
and a reviewed `svt_dup` hook. That hook has exactly two cases:

1. For a frozen source, allocate a new interpreter-local handle, attach the
   AV/HV values cloned for the child interpreter, point at the same
   immutable native store, and retain the store with its thread-safe
   reference count.
2. For a mutable source, create no usable native-store reference in the
   child. Mark the child handle unavailable. Every method except
   destruction throws `XPERL.GRAPH.THREAD_CLONE_REQUIRES_FROZEN`. Do not
   freeze the parent, copy the mutable store, or give the child implicit
   access to it.

`CLONE_SKIP` is class-wide, so it cannot implement this policy by itself.
The duplication hook uses the clone parameter and the supported SV
duplication facilities to attach the child's AV/HV values. It never retains
a parent-interpreter `SV *`. If any step fails, it releases the store
reference, frees the partial handle, and leaves no magic pointer that
destruction could free twice.

The ordinary `clone` method deep-copies logical state. A frozen clone stays
frozen. `mutable_copy` is the explicit way to get an independent mutable
graph. Neither operation shares a store.

Perl closures, generators and XS cursors are interpreter-local. The native
cursor class keeps its class-wide `CLONE_SKIP` permanently and has no
duplication hook, so an inherited wrapper has no usable cursor in the
child. Code in a child thread creates a new cursor over its cloned handle
to the frozen store. Demonstrate thread behavior in a threaded DEBUGGING
build.

Serialization should describe public vertices, names, labels and edge
tuples under a versioned schema. Never serialize native pointers,
capacities, packed words, tombstones or representation mode as
authoritative data.
