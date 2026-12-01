# Serialization library integration

Immediate XPerl priorities, requested on 2026-12-01: bundle `Sereal`,
`Sereal::Encoder`, `Sereal::Decoder` and `Protobuf`. Database-driver
implementation remains deferred. The async introduction is complete;
its broader production-qualification gates remain separate work.

## Release baseline

Current stable candidates, checked against MetaCPAN release metadata on
2026-12-01:

| Distribution | Candidate | Existing XPerl ports evidence |
| --- | --- | --- |
| Sereal-Decoder | 7.009 | 7.001 installed with `repair-v5.45.5`, covering reference-counted-stack custom operations |
| Sereal-Encoder | 7.009 | 7.001 installed with `xperl-hash-entries` |
| Sereal | 7.009 | 7.001 installed; the current wrapper requires Encoder and Decoder 7.009 |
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
- [ ] Compare the existing Decoder and Encoder compatibility patches with
  the selected sources. Verify equivalent upstream fixes or register the
  required exact-release patches in `xperl-cpan-ports`.
- [ ] Build and test Decoder, Encoder and the Sereal wrapper with the target
  interpreter before importing them. Make upstream fixes in the upstream
  checkout, with corresponding ports records where required.
- [ ] Import the distributions using the core module workflow. Update module
  ownership, distribution mappings, customization fingerprints, MANIFEST,
  documentation and release notes together.
- [ ] Validate compression support, shared and cyclic structures, Unicode,
  object hooks, and interoperability with an ordinary Perl installation.

## Protobuf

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
