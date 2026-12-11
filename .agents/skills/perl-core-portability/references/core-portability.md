# Core Portability Reference

## Canonical Docs

- `pod/perlhacktips.pod`: C portability, macros, debugging, and platform notes.
- `pod/perlport.pod`: Perl-level portability behavior.
- `pod/perlebcdic.pod`: EBCDIC and native character set handling.
- `pod/perllocale.pod`: locale behavior and risks.
- `pod/perlthrtut.pod`: thread behavior visible to users.
- `INSTALL`, `README.*`, `Porting/README.pod`: build and platform guidance.

## Key Files

- `perl.h`, `handy.h`, `config.h`, `config_h.SH`: core portability macros and config-derived feature gates.
- `utf8.h`, `ebcdic_tables.h`, `regen/charset_translations.pl`: native/Unicode/EBCDIC mapping.
- `locale.c`, `locale_table.h`, `regen/locale.pl`: locale state and generated tables.
- `intrpvar.h`, `perlvars.h`, `thread.h`: interpreter globals, thread-local state, multiplicity.
- `hints/`, `Cross/`, `win32/`, `vms/`, `os2/`, `README.*`: platform-specific build and code conventions.
- `makedef.pl`, `embed.fnc`, `mathoms.c`: exports and binary compatibility surface.

## Risk Checks

- C dialect: avoid assuming C99/C11 features, GNU extensions, declaration-after-statement support, or compiler warnings semantics unless established nearby.
- Characters: name the character and let a macro or the compiler supply the number. Do not reason from ASCII bit patterns. See "What Differs on EBCDIC".
- Locale: avoid process-global locale surprises; account for UTF-8 locale, thread safety, and `LC_*` categories.
- Threads/multiplicity: avoid direct globals where interpreter-local state is required; check clone, teardown, and `PERL_IMPLICIT_CONTEXT`.
- Platforms: do not assume Unix paths, file descriptors, fork, symlinks, signals, case-sensitive filesystems, or ELF exports.

## What Differs on EBCDIC

Perl runs on EBCDIC as well as on ASCII platforms. `ebcdic_tables.h` has
tables for code pages 1047 and 037. Three things differ there, and each one
breaks a different habit:

- The native code of every character below 256 is different. A numeric
  constant or escape such as `0xE0` or `\xE0` names a native byte, so it
  names a different character.
- A different set of bytes is UTF-8 invariant. The invariants are the 160
  code points U+0000 to U+009F, wherever the code page puts them. They are
  not the bytes below 0x80.
- Every UTF-8 encoded character has different bytes. Perl's "UTF-8" on
  EBCDIC is UTF-EBCDIC. It carries five payload bits in a continuation
  byte instead of six, and then maps each byte through a code page table.

The rule for both code and tests is to forget the bit patterns. Name the
character and let a macro or the compiler supply the number. Karl
Williamson made this point about tests when reviewing
[Perl/perl5 PR #25156](https://github.com/Perl/perl5/pull/25156). The
values and C idioms below were taken from the source to carry it over to
code.

Some concrete values, from `ebcdic_tables.h` and `pod/perlebcdic.pod`:

| | ASCII platform | EBCDIC 1047 |
|---|---|---|
| `\xE0` | a with grave, folds with `\xC0` | backslash, folds to itself |
| `\xE1` | a with acute | DIVISION SIGN |
| `\x40`, `\x41` | `@` and `A`, both invariant | SPACE, and NO-BREAK SPACE which is variant |
| `\xF7` | DIVISION SIGN | digit 7 |
| `a`, `A`, `0` | 0x61, 0x41, 0x30 | 0x81, 0xC1, 0xF0, all invariant |
| `\n` | 0x0A | 0x15 |
| U+00E0 | native 0xE0 | native 0x44 |
| U+00E0 encoded | C3 A0 | 8B 41 |
| U+3000 encoded | E3 80 80 | CE 41 41 |
| ASCII case bit | 0x20 | 0x40 |
| `UTF8_MAXBYTES` | 13 | 14 |

### C Idioms

The macros in `utf8.h` and `utfebcdic.h` have the same names on both
platforms and different definitions. Code that uses them is right on both.
Code that tests a byte against a number is right on one.

| Wrong idiom | Why it fails on EBCDIC | Use instead |
|---|---|---|
| `c < 0x80`, `!(c & 0x80)`, "high bit" | Invariants are not the low half of the byte range. `'a'` is 0x81 and invariant. 0x41 is variant. | `UVCHR_IS_INVARIANT(cp)`, `UTF8_IS_INVARIANT(byte)`, `NATIVE_BYTE_IS_INVARIANT(byte)` |
| `0x41`, `'\012'`, `0xDF` for a character | The number is a different character. | `'A'`, `'\n'`, `LATIN1_TO_NATIVE(0xDF)`, or a name from `unicode_constants.h` such as `LATIN_SMALL_LETTER_SHARP_S_NATIVE` |
| `(b & 0xC0) == 0x80`, `b & 0x3F`, `<< 6` | Continuation bytes carry five bits and are not a contiguous native range. | `UTF8_IS_CONTINUATION(b)`, `UTF_CONTINUATION_MASK`, `UTF_ACCUMULATION_SHIFT` |
| Comparing a start byte with a number, or testing a numeric range of start bytes | Native start bytes have other values and are interleaved with invariants. `'a'` at 0x81 lies between the start bytes 0x80 and 0x8A. | `UTF8_IS_START(b)`, or compare `NATIVE_UTF8_TO_I8(b)` values |
| `c ^ 0x20`, `c \| 0x20` for case | The ASCII case bit is 0x40, and non-ASCII letters follow no such rule. | `toLOWER()`, `toFOLD()`, the `PL_fold` tables |
| `c >= 'a' && c <= 'z'` | Letters are not contiguous. Only `'0'` to `'9'` are. | `isLOWER_A()` and the other `handy.h` class macros |
| A literal 13 for the longest character | It is 14. | `UTF8_MAXBYTES` |

`pod/perlhacktips.pod` names two conversion macros, `UNICODE_TO_NATIVE` and
`NATIVE_TO_UNICODE`, that the headers do not define. The macros are
`UNI_TO_NATIVE()` and `NATIVE_TO_UNI()`.

Comments in existing code often say "high bit" or "ASCII" where the code
correctly uses the invariant macros. `pod/perlhacktips.pod` warns about
this. Follow the macros, not the comments.

### UTF-8 in C

These are Karl Williamson's recommendations in review, newest first where
they have changed:

- Decode with the `utf8_to_uv()` family. `utf8_to_uvchr()` is deprecated as
  unsafe, and `utf8_to_uvchr_buf()` is discouraged. Prefer names with `uv`
  in new code, such as `uv_to_utf8()`. Names with `uni` may mean standard
  Unicode numbering, which almost no code wants.
  ([#22541](https://github.com/Perl/perl5/pull/22541#discussion_r1813335039),
  [#24937](https://github.com/Perl/perl5/pull/24937#discussion_r4399291956))
- Use the length that a validating call returned. Calling `UTF8SKIP()` as
  well trusts a byte that may be malformed.
  ([#24346](https://github.com/Perl/perl5/issues/24346#issuecomment-4195727453))
- A string which falsely claims to be UTF-8 may give a wrong answer. It must
  never make us read outside its buffer. Keep the bounds check in release
  builds, not only under `DEBUGGING`.
  ([#10194](https://github.com/Perl/perl5/issues/10194#issuecomment-4149110949),
  [#21246](https://github.com/Perl/perl5/pull/21246#discussion_r1740271675))
- Avoid adding `#ifdef EBCDIC`. The right macro almost always makes it
  unnecessary.
  ([#22663](https://github.com/Perl/perl5/pull/22663#issuecomment-2420737945))
- Use `toCTRL()` to go between a control and its letter, and
  `NATIVE_TO_LATIN1()` before testing for a range of controls.
  ([#24136](https://github.com/Perl/perl5/pull/24136#discussion_r2795784364))
- Comments have to be true on EBCDIC too. "The first byte is C2 or C3" is
  not.
  ([#22114](https://github.com/Perl/perl5/pull/22114#issuecomment-2032454525))

Encoded length and order differ as well:

| Code points encoded in | UTF-8 | UTF-EBCDIC |
|---|---|---|
| 2 bytes, up to | U+07FF | U+03FF |
| 3 bytes, up to | U+FFFF | U+3FFF |
| 4 bytes, up to | U+10FFFF | U+3FFFF |
| 5 bytes, up to | | U+10FFFF |

Comparing UTF-8 strings as bytes gives code point order on ASCII. On EBCDIC
it does not below U+0100, by either native or Unicode numbering.

### Checking on EBCDIC

An ASCII run cannot show these mistakes. Every conversion is an identity
there, and every expected string matches.

`Porting/ebcdic/ebcdic-perl` builds an EBCDIC miniperl on Linux. It was
proposed in [PR #25181](https://github.com/Perl/perl5/pull/25181), so a
checkout may not have it. Its POD says how it works and what it cannot do.

```sh
perl Porting/ebcdic/ebcdic-perl build
perl Porting/ebcdic/ebcdic-perl run -e 'print ord "A"'
perl Porting/ebcdic/ebcdic-perl test t/re/pat.t
```

Run the same test on the ordinary miniperl, as many fail there too for want
of XS. Check that the test ran. One that needs XS is skipped and shows
nothing. Look as well for tests that pass without testing what they mean
to. `\xE9` is `Z` on EBCDIC, so a test that uses it as a letter outside
ASCII may pass for the wrong reason.

This miniperl only does code page 1047. It is not z/OS, so do not report a
pass as one.

Without it, look the values up.

`pod/perlebcdic.pod` has a table of all 256 characters in hex. The columns
are Latin-1, code page 0037, code page 1047, POSIX-BC, the UTF-8 bytes and
the UTF-EBCDIC bytes for 1047:

```sh
awk '/^=head2 Table in hex/,/^=head1 IDENTIFYING/' pod/perlebcdic.pod |
    grep -F -e '<a WITH GRAVE>' -e '<NON-BREAKING SPACE>'
```

A character whose UTF-EBCDIC column shows two bytes is variant. The
authoritative values are `PL_a2e`, `PL_e2a`, `PL_utf2e` and `PL_e2utf` in
`ebcdic_tables.h`, which has one set per code page.

With those values, redo by hand the bit test that the code under review
performs. For characters above U+00FF there is no table, and working out
UTF-EBCDIC bytes by hand is error-prone. Keep such bytes out of tests.

A lookup shows what a value is. It does not show what the code does with
it. State in the work report whether the change was run on the EBCDIC
miniperl or not at all. When a change depends on something that neither can
settle, say so and ask for a run on z/OS before it is merged.

## Character Representation Contracts

The interfaces below use **native-Unicode code points**. This is a hybrid
numbering convention: values 0..255 use native character numbering, while
values above 255 use standard Unicode numbering. On ASCII platforms these
agree throughout. On EBCDIC platforms the low 256 values differ. A
native-Unicode code point is not restricted to one byte.

Use this term to disambiguate the numbering, rather than replacing "Unicode"
with "native" and leaving the range unclear. Do not add a conversion just
because code handles Unicode or needs to work on EBCDIC.

Before adding a conversion, identify both contracts: what representation does
the producer return, and what representation does the consumer accept? If both
use native-Unicode numbering, pass the value directly. Check the implementation and API docs
rather than inferring the contract from the function name.

| Producer or consumer | Representation |
|---|---|
| Members of `PL_HasMultiCharFold` | Native-Unicode code points |
| `valid_utf8_to_uv()` result | Native-Unicode code point decoded from native UTF-8 |
| `to_uni_fold()` / `toFOLD_uvchr()` input and code-point result | Native-Unicode code points; the full fold is written separately as native UTF-8 |
| `to_uni_upper()` / `toUPPER_uvchr()` input and code-point result | Native-Unicode code points, including values above 255; the full uppercase mapping is written separately as native UTF-8 |
| `uvchr_to_utf8()` / `uv_to_utf8()` input | Native-Unicode code point |
| `UNI_TO_NATIVE()` | Standard Unicode numbering to native-Unicode numbering; values above 255 are unchanged |
| `NATIVE_TO_UNI()` | Native-Unicode numbering to standard Unicode numbering; values above 255 are unchanged |

For example, a value obtained by iterating `PL_HasMultiCharFold` is already
suitable for `to_uni_fold()`. Applying `UNI_TO_NATIVE()` first is wrong. ASCII
tests cannot expose this mistake because the conversion is an identity there.
Conversely, `UNI_TO_NATIVE(0xDF)` is appropriate when a literal Unicode U+00DF
number is being introduced into native-Unicode processing.

The API documentation states this hybrid convention explicitly under
`UVCHR_IS_INVARIANT` in `pod/perlapi.pod` (source: `utf8.h`). That POD also
documents `NATIVE_TO_UNI` and `UNI_TO_NATIVE`. `pod/perlebcdic.pod`, "Function
Differences", illustrates the distinction using `pack("U", ...)` for standard
Unicode numbering and `pack("W", ...)` for native-Unicode numbering. Some
individual APIs describe their input merely as "Unicode" or "native";
check their implementations before treating that wording as a precise contract.

Keep codepoint numbering separate from byte encoding. `UNI_TO_NATIVE()` does
not decode a UTF-8 string. Native UTF-8 means UTF-8 on ASCII platforms and
UTF-EBCDIC on EBCDIC platforms; use the core encoders, decoders and boundary
macros for encoded data.

### Test Fixtures

Write a character as a literal or a mnemonic where it has one: `'A'`,
`"\e"`, `"\n"`. For any other below 256, say which Unicode character it is
and convert it, with `uni_to_native()` from `t/charset_tools.pl` or with
`utf8::unicode_to_native()`. An escape such as `\xE0` by itself only names a
byte.

`\N{U+E0}` is the same character everywhere, but it also selects Unicode
rules. A double-quoted string becomes UTF-8 and a `/d` pattern becomes `/u`.
That is by design. Use it where the test wants those rules.

Test patterns and targets both as UTF-8 and not. The engine takes different
paths for them.

Numeric character escapes below `0x100` select native values, not portable
Unicode characters. `pod/perlhacktips.pod`, "Assuming the character set is
ASCIIish", lists the few values that are the same everywhere. One of them
is `\x{B6}`, PILCROW SIGN, which does not fold. Its byte is the same only
in a string that is not UTF-8 encoded. It is a variant character, so its
encoded bytes differ by platform. `\x{F7}` is no substitute, because it is
the digit 7 on EBCDIC. Explain such a choice next to the test.

Converting a character makes the test name the right character. It does
not make platform-specific output portable. Expected text that shows native
code point numbers, encoded bytes, native sort order, or a choice the core
made from bit patterns is different on EBCDIC whatever the input was. Run
that kind of comparison on ASCII platforms only, and skip it when
`$::IS_EBCDIC` is true. The `perl-regex-engine` reference covers the regex
case.

For a converted fixture:

```perl
my $sharp_s = uni_to_native("\x{DF}");
my $subject = "Stra${sharp_s}e";
```

Convert the intended character before composing the pattern or subject. Do
not pass an arbitrary mixed string such as `"Stra\x{DF}e"` to that helper:
its ordinary letters already use native numbering, and the helper converts
every character. Preserve the fixture's UTF-8 flag when byte versus upgraded
representations are part of the test. Use Perl's `'a' .. 'z'` range instead of
arithmetic on `ord('a')`, since EBCDIC letters are not contiguous.

Distinguish character constants from intentional native-byte enumeration:
testing every value in `0 .. 255` does not require converting those values.
Check pattern construction, subjects and expected debug output together.

These contracts address Karl Williamson's review of Perl/perl5 PR #24937,
especially comments 4321407197 and 4317353478. Source contracts belong beside
the APIs and data declarations as well as in contributor guidance.

## Tests

```sh
./perl -Ilib t/porting/globvar.t
./perl -Ilib t/porting/libperl.t
./perl -Ilib t/porting/regen.t
make test_harness TEST_FILES='run/locale.t op/threads.t op/utf8*.t io/utf8.t uni/*.t'
make test_harness TEST_FILES='../ext/XS-APItest/t/locale.t ../ext/XS-APItest/t/thread.t ../ext/XS-APItest/t/win32.t'
```

Use platform-specific smoke results when local hardware cannot exercise the risk.

## Useful Searches

```sh
rg -n "UTF_EBCDIC|EBCDIC|NATIVE_TO_(LATIN1|UNI)|LATIN1_TO_NATIVE|UNI_TO_NATIVE|NATIVE_UTF8_TO_I8|I8_TO_NATIVE_UTF8" handy.h utf8.h ebcdic_tables.h regen/charset_translations.pl pod/perlebcdic.pod
rg -n "locale|LC_|setlocale|uselocale|sync_locale|utf8 locale" locale.c perl.h pod/perllocale.pod t/run/locale.t ext/XS-APItest/t/locale.t
rg -n "MULTIPLICITY|PERL_IMPLICIT_CONTEXT|dTHX|pTHX|aTHX|thread" perl.h intrpvar.h perlvars.h thread.h sv.c mg.c t/op/threads.t ext/XS-APItest/t/thread.t
rg -n "WIN32|VMS|OS2|AIX|HAS_|I_\\w+|d_\\w+" Configure config_h.SH hints Cross win32 vms os2 README.*
```
