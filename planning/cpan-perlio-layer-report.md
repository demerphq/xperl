# CPAN PerlIO layer survey for async IO

Date: 2026-12-02

This is a source-based survey and a proposed audit plan. It does not report
CPAN modules installed or tested against this XPerl worktree.

## Current XPerl boundary

`XPerl::Async::IO` accepts audited `:unix`, `:perlio`, `:crlf`, and native
UTF-8 encoding stacks on sockets and pipes. The exact stack is checked on
each native operation. The current CRLF order is
`:crlf:encoding(UTF-8)`; CRLF above UTF-8 is unsupported. `:stdio`, `:utf8`
alone, unknown layers, and unaudited codecs are rejected by the native path.
The separate legacy raw-descriptor path has different byte-only constraints
and bypasses PerlIO buffering.

Worker-backed regular files are opened through this adapter. Their file
transport runs filesystem calls on workers while buffering and encoding
callbacks remain on the owning interpreter. The supported file scope and
validation are recorded in [the parity report](async-io-parity.md) and
[the file transport report](async-file-transport.md). This remains an
experimental API. Neither path automatically accepts an arbitrary
third-party layer.

These distinctions matter because PerlIO is a stack of active operation
implementations, not just a label on a handle. A layer can buffer, transform,
call back into Perl, retain input, or emit output only during flush/close.
Perl's `PerlIO::via` explicitly implements layers in Perl and exposes methods
such as `READ`, `WRITE`, `FLUSH`, `CLOSE`, `SEEK`, and `TELL`.
[PerlIO::via documentation](https://metacpan.org/release/EHERMAN/perl-5.45.5/view/ext/PerlIO-via/via.pm)

## Representative layers

| Layer or distribution | What it is | Why it belongs in the audit |
| --- | --- | --- |
| `:unix`, `:perlio`, `:crlf`, `:encoding` | Perl core layers, not standalone CPAN distributions | Existing native qualification covers exact audited instances and stack order. `:crlf` must retain split CR/LF state; encoders and decoders must preserve state across waits. The current core `PerlIO` documentation describes the built-in layers and newline translation. [PerlIO in Perl 5.42.2](https://metacpan.org/release/SHAY/perl-5.42.2/view/lib/PerlIO.pm) |
| `:stdio` and `:utf8` | Perl core layer/pseudo-layer, not CPAN add-ons | They are not native async-qualified. `:stdio` owns libc buffering and bypasses lower layers; `:utf8` sets a flag but does not itself validate UTF-8. Keep as negative controls. [PerlIO in Perl 5.42.2](https://metacpan.org/release/SHAY/perl-5.42.2/view/lib/PerlIO.pm) |
| `PerlIO::via` | Core bridge for user-defined Perl callback layers; not itself a particular transforming layer | Audit the bridge and individual callback class separately. Arbitrary Perl callbacks cannot be presumed safe to retry, finish, seek, or execute on worker threads. A shared bridge registration is not proof every class is compatible. [PerlIO::via documentation](https://metacpan.org/release/EHERMAN/perl-5.45.5/view/ext/PerlIO-via/via.pm) |
| `PerlIO::via::gzip` (PerlIO-via-gzip 0.03) | CPAN PerlIO::via subclass using `IO::Compress::Gzip` and `IO::Uncompress::Gunzip` | Concrete Perl callback/compression example. Its docs state flush closes the compressor to produce a valid gzip file, so finish, repeated flush, cancellation, and close behavior need careful examination. [module documentation](https://metacpan.org/release/MAJENSEN/PerlIO-via-gzip-0.03/view/lib/PerlIO/via/gzip.pm) |
| `PerlIO::gzip` (PerlIO-gzip 0.20) | Separate CPAN XS PerlIO layer | Independent implementation, not the `:gzip` alias for the via subclass. It compresses or decompresses but does not support both directions on one read/write handle. Check partial input/output, trailer validation/emission, flush and close errors. [module documentation](https://metacpan.org/pod/PerlIO%3A%3Agzip) |
| `PerlIO::utf8_strict` (PerlIO-utf8_strict 0.010) | Separate CPAN UTF-8 validation layer | It checks input correctness unlike core `:utf8`. Test malformed sequences split across reads, error recovery, and write behavior; do not infer support from a UTF-8 name. [module documentation](https://metacpan.org/pod/PerlIO%3A%3Autf8_strict) |
| `PerlIO::eol` (PerlIO-eol 0.18) | Separate CPAN line-ending normalization layer | Supports several input and output newline conventions, mixed-newline warning/fatal policies, and recommends removing other CRLF/encoding layers first. It is not the built-in `:crlf`; test retained partial CR and ordering. [module documentation](https://metacpan.org/pod/PerlIO%3A%3Aeol) |
| `PerlIO::locale` (PerlIO-locale 0.07) | Separate CPAN layer choosing encoding from active locale | Locale-dependent codec choice and mutable process locale make this a policy/codec audit, not a newline layer or fixed UTF-8 case. [module documentation](https://metacpan.org/pod/PerlIO%3A%3Alocale) |

## Compatibility matrix for later work

For each candidate, record exact distribution version/archive digest, Perl
revision and build configuration, OS, full layer stack and order, operation,
and result. Separate observations from any proposed registration or support
claim.

| Dimension | Evidence to collect |
| --- | --- |
| Discovery and identity | Layer name, concrete table identity, arguments, bottom transport, and whether the support query rejects modified/copied tables. Confirm negative cases fail before consuming or accepting bytes. |
| Read | Short native chunks, would-block between transform units, EOF, malformed/truncated input, retained read-ahead, and retry after timeout/cancellation. Check decoded values and underlying byte progress. |
| Write | Short writes at every boundary, pending encoded/compressed suffix, repeated retry, timeout/cancellation, and duplex direction changes. Verify accepted input is neither lost nor duplicated. |
| Finalization | Explicit finish, repeated finish, flush, normal close, empty stream, partial final character, compressor trailer/checksum, and errors at each stage. Confirm whether finalization is irreversible and bytes emitted. |
| Position and mode | Seek/tell with buffered input/output and transformed data; read-only, write-only, append and update modes; cloning/duplication; raw descriptor takeover. Reject unsupported combinations explicitly. |
| Callback and ownership | For via layers, callback exceptions, re-entry, callback-triggered close, destruction, interpreter cloning, and proof callbacks remain on the owning interpreter rather than workers. |
| Portability | Repeat supported claims on declared OS/build configurations, including threads/multiplicity where available. Locale cases must record locale and active encoding. |

An audit should first establish semantics against ordinary PerlIO, then
exercise the same cases through async operations. Passing installation,
compile, or synchronous tests alone is not evidence for native qualification.

## Suggested isolated install set

For a later trial, install into a dedicated prefix against the exact built
XPerl interpreter, recording archive digests and dependencies:

- `PerlIO-utf8_strict` — codec validation candidate.
- `PerlIO-gzip` — XS compression layer.
- `PerlIO-via-gzip` — Perl callback compression layer and compression-module
dependencies.
- `PerlIO-eol` — newline normalization candidate.
- `PerlIO-locale` — locale-selected encoding candidate.

`PerlIO::via` and the built-in `:crlf`, `:encoding`, `:stdio`, and `:utf8`
controls come from the target Perl distribution; they are not CPAN packages
to install for this matrix. Use core `:crlf:encoding(UTF-8)` as the positive
newline/codec control, and `:stdio` / `:utf8` alone as expected rejection
controls. Add other modules only when a concrete user stack warrants their
auditing. None of the CPAN candidates above is currently claimed as async
compatible.
