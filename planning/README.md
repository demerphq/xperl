# Development planning

This directory contains proposals, investigations and review tools for
Perl-core development. Installed documentation belongs in `pod/`; generated
HTML, model responses and temporary build output belong under the workspace
`tmp/` directory.

## Immediate priorities

The [master TODO list](TODO.md) collects open work across all areas and
links to the detailed notes. An item may appear both there and in its
own note.

The next library additions are `Sereal`, `Sereal::Encoder`,
`Sereal::Decoder` and `Protobuf`, requested on 2026-12-01. Start with the
Sereal distributions, then integrate Protobuf. See the
[serialization integration checklist](serialization-integration.md).
Database-driver implementation remains deferred.

For the XS statistics library, see the [XStats implementation plan](xstats.md).

For XPerl exceptions and diagnostics, start with:

- [Perl interface](../pod/perlexcept.pod) and
  [implementation details](../pod/perlexcephack.pod).
- [Remaining work](perl-core-structured-errors.md) and the
  [translation language queue](diagnostic-language-queue.md).
- [Generated table layout](diagnostic-data-layout.md).
- [Classification reports](diagnostic-classification.md) and
  [producer-based review workflow](diagnostic-classification-review.md).
- [Class browser and source-reference tools](exception-system-guide/README.md).

The registry, previous classification assignments and source-context files
are inputs to the review tools. Previous assignments are review evidence;
the catalog defines the current runtime classes.
