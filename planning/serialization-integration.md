# Serialization library integration

Immediate XPerl priorities, requested on 2026-12-01: bundle `Sereal`,
`Sereal::Encoder`, `Sereal::Decoder` and `Protobuf`. Database-driver
implementation remains deferred. The async introduction is complete;
its broader production-qualification gates remain separate work.

Protobuf integration is on hold pending the user's review of its full
dependency closure. Preparatory work that removes Template Toolkit,
Path::Tiny, Capture::Tiny and JSON::MaybeXS and makes Log::Any optional is
parked, unpushed, in `parked/protobuf-xperl-prep/` in the perldev
workspace. Its report recommends replacing Moo and Type::Tiny with plain
Perl upstream; that decision is open. Continue Sereal independently; do
not import Protobuf or its additional dependencies before that review is
complete and the user authorizes proceeding.

For Protobuf, Template Toolkit and AppConfig are excluded dependencies.
Keep the ordinary-Perl installation fix separate from XPerl bundling work.

## Dependency policy and Sereal assessment

Use the core/XPerl module build and test framework. Check existing core
facilities first, then consider a small local replacement for the actual
use, and add an external dependency only when neither approach suffices.
This selection policy currently applies to Sereal.

The Sereal dependency preparation needs no new public module imports:

| Listed prerequisite | Core facility or existing source | Decision |
| --- | --- | --- |
| XSLoader | Already bundled | Reuse |
| Test::Warn | Bundled Test2::Tools::Warnings, with Test::More assertions | Reuse core warning capture and retain warning-count checks |
| Test::LongString | Test::More::is | Replace the string comparison; remove the unused shared import |
| Test::Differences | No calls in the selected test sources | Remove the unused prerequisite |
| Test::Deep | Bundled Test2::Compare | Run canonical-value comparisons without an external helper; retain the additional Test::Deep comparison when available |
| Devel::CheckLib | Already bundled inside Sereal's inc directory | Use the existing build-only copy; do not install another public module |
| MakeMaker, ParseXS and other base modules | Already bundled | Reuse |

The test adaptations are prepared in the full `sereal-upstream` clone on
`xperl/core-test-prerequisites`. Affected Decoder and Encoder tests pass
with the source-tree XPerl interpreter, bundled Test2/Test::More, and the
previously built 7.009 extensions from the disposable release tree. This
checks the dependency substitutions; it is not a core import or a complete
Sereal qualification run. Register any adaptation against the exact
release before applying it in the core import; these local source changes
are not a ports record.

Sereal, Encoder and Decoder 7.009 were imported into core on 2026-12-08
from the upstream tag, with the core-build, nmake/MSVC and test fixes from
`sereal-upstream` branch `xperl/sereal-7.009-core`. Those fixes are handed
to the Sereal repository as `fix/perl-core-bundling`. Both ports-registry
patches were already in 7.009, so the registry needed no change. The move to
7.012 on 2026-12-10 dropped every customization: that release has them all.

## Release baseline

Current stable candidates, checked against MetaCPAN release metadata on
2026-12-01:

| Distribution | Candidate | Existing XPerl ports evidence |
| --- | --- | --- |
| Sereal-Decoder | 7.012 | 7.001 installed with `repair-v5.45.5`, covering reference-counted-stack custom operations |
| Sereal-Encoder | 7.012 | 7.001 installed with `xperl-hash-entries` |
| Sereal | 7.012 | 7.001 installed; the current wrapper requires Encoder and Decoder 7.012 |
| Protobuf | 0.14 | 0.09 failed during build; inspect and reproduce the recorded failure against the selected release |

`Protobuf` means the CPAN distribution of that name, whose current release
uses upb and includes a `Google::ProtocolBuffers::Dynamic` compatibility
interface. It is distinct from the separate
`Google-ProtocolBuffers-Dynamic` distribution.

Sources: [Sereal](https://metacpan.org/dist/Sereal),
[Encoder](https://metacpan.org/dist/Sereal-Encoder),
[Decoder](https://metacpan.org/dist/Sereal-Decoder),
[Protobuf](https://metacpan.org/dist/Protobuf). Candidate versions must be
confirmed when importing. Ports records for older versions establish
previous observations, not compatibility of the new releases.

## Sereal

- [ ] Obtain and fingerprint the selected upstream release archives; inspect
  their licenses, dependencies and build requirements.
- [x] Compare the existing Decoder and Encoder compatibility patches with
  the selected sources. Verify equivalent upstream fixes or register the
  required exact-release patches in `xperl-cpan-ports`.
- [x] Build and test Decoder, Encoder and the Sereal wrapper with the target
  interpreter before importing them. Make upstream fixes in the upstream
  checkout, with corresponding ports records where required. Done on
  Linux and on Windows with MSVC, locally and in CI.
- [x] Import the distributions using the core module workflow. Update module
  ownership, distribution mappings, customization fingerprints, MANIFEST,
  documentation and release notes together.
- [ ] Validate compression support, shared and cyclic structures, Unicode,
  object hooks, and interoperability with an ordinary Perl installation.
  Sereal's own suite covers the first five and passes in core; the round
  trip against an ordinary Perl has not been run.

## Protobuf

- [ ] Obtain the user's approval to proceed after dependency review.
- [ ] Audit the selected release's native upb sources, generated artifacts,
  compiler requirements and build-time tools. Establish what an offline
  source build requires.
- [ ] Resolve the runtime dependency closure before importing. The candidate
  declares Moo, Type::Tiny/Types::Standard, JSON::MaybeXS and Log::Any as well
  as existing base modules; do not assume these dependencies already ship.
- [ ] Reproduce the ports-registry build failure where applicable. Fix
  compatibility upstream and record exact-release ports patches or verified
  equivalent fixes before the core import.
- [ ] Import Protobuf and its agreed dependencies with ownership, licenses,
  generated-file provenance, customization records and distribution metadata.
- [ ] Validate schema loading and generated code, proto2/proto3 behavior,
  repeated and map fields, oneof, unknown fields, Unicode, binary data and
  64-bit values. Check interoperability with an independent implementation
  and exercise each engine that the bundled distribution provides.

## Completion

- [ ] Run upstream and core integration coverage in ordinary, threaded,
  reference-counted-stack and debug configurations, with focused sanitizer
  checks for XS ownership where relevant.
- [ ] Exercise Windows and macOS builds while continuing independent local
  work; do not serialize the integration around slow hosted jobs.
- [ ] Verify a clean source distribution and installed-interpreter imports
  and round trips. Check static extension registration where supported.
- [ ] Run the bundled-ports consistency check, relevant Porting checks, and
  a clean complete core checkpoint after integrating the additions.
- [ ] Record the selected release hashes, build configurations and validation
  scope before marking the integration complete.
