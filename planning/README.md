# Development planning

Working notes for XPerl development. Nothing here is shipped, and nothing
outside this directory may depend on it (`t/porting/planning.t` enforces
that). Installed documentation belongs in `pod/` or in a module's POD;
generated output and build trees belong in the workspace `tmp/` directory.

Keep this directory small. When work lands, move any explanation that is
still useful into the shipped documentation and delete the note; git
history keeps the rest.

## Where to start

- [TODO.md](TODO.md) is the single list of open work, with links to the
  notes below.
- [IDEAS.md](IDEAS.md) collects possible future work without a plan.

## Live notes

| Note | Covers |
| --- | --- |
| [async-production-plan.md](async-production-plan.md) | Open production gates for async support, and the TLS track |
| [libuv-backend.md](libuv-backend.md) | libuv backend design and the gates before Gate B |
| [libuv-threadpool.md](libuv-threadpool.md) | Moving disk, DNS and file I/O onto the libuv thread pool |
| [async-database-drivers.md](async-database-drivers.md) | Deferred design for async database access |
| [dispatch_on_todo.md](dispatch_on_todo.md) | Open and deferred dispatch/on work |
| [perl-core-structured-errors.md](perl-core-structured-errors.md) | Remaining structured-error work |
| [exception-model-proposal.md](exception-model-proposal.md) | [Review questions](exception-model-proposal.md#summary), exception-first traps and explicit groups |
| [diagnostic-language-queue.md](diagnostic-language-queue.md) | Translation packs still to produce or review |
| [diagnostic-translation-review.md](diagnostic-translation-review.md) | Proposed translation review tooling |
| [serialization-integration.md](serialization-integration.md) | Sereal and Protobuf integration |
| [xgraph.md](xgraph.md) | Remaining XGraph phases |
| [types.md](types.md) | Type syntax specification (not started) |
| [fork-substrate.md](fork-substrate.md) | Core child-process tracking (idea) |
| [call-overhead.md](call-overhead.md) | Call overhead measurements and remaining design questions |
| [conceptual-integrity-plan.md](conceptual-integrity-plan.md) | Language consistency fixes and open decisions, answering [conceptual-integrity.md](conceptual-integrity.md) |
| [mop-plan.md](mop-plan.md) | Proposed meta-object protocol: read-only mirrors for packages, classes, subs and multisub clauses, with open decisions M1 to M17 |

## Elsewhere

- Exceptions and diagnostics: [perlexcept](../pod/perlexcept.pod),
  [perlexceptguts](../pod/perlexceptguts.pod), and the review tools in
  [Porting/diag-review](../Porting/diag-review/README.md).
- Generator and task internals:
  [perlgeneratorguts](../pod/perlgeneratorguts.pod).
