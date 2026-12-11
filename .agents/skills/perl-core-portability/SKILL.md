---
name: perl-core-portability
description: "Use when handling Perl core portability: C dialect limits, EBCDIC/native character macros, locale, threads, multiplicity, globals, hints, Cross, VMS, Windows, OS/2, or AIX."
---

# Perl Core Portability

Assume unusual platforms and build options are real. Check existing macros, platform READMEs, hints, and porting tests before introducing a convenient C or POSIX assumption.

## Character-set rules

Do not reason from ASCII bit patterns. On EBCDIC the native code of every
character below 256, the set of UTF-8 invariant bytes, and the bytes of
every UTF-8 encoded character are all different.

- Write `'A'` and `'\n'`, not `0x41` and `'\012'`. Use
  `LATIN1_TO_NATIVE(0xDF)` or a `unicode_constants.h` name for a character
  with no literal.
- Test invariance with `UVCHR_IS_INVARIANT()` or `UTF8_IS_INVARIANT()`,
  never with `< 0x80` or the high bit.
- Use the `utf8.h` macros for start bytes, continuation bytes, shifts and
  lengths. Their numeric values differ on EBCDIC.
- In tests, write a letter, digit or punctuation mark as itself. Convert
  any other character below 256 with `t/charset_tools.pl`. Use `\N{U+XX}`
  only where the test wants Unicode rules. Skip on EBCDIC any comparison of
  output that shows native code numbers, encoded bytes or sort order.
- An ASCII run cannot show a mistake of this kind. Run the test on the
  EBCDIC miniperl, as the reference describes under "Checking on EBCDIC".
  Say in the work report whether you did. It is not a z/OS run.

## Workflow

1. Identify which portability axis is involved: C dialect, character set, locale, threads, multiplicity, platform build, or exported globals.
2. Prefer existing core macros over direct libc, byte, global, or compiler-specific assumptions. Many core character interfaces use native-Unicode code points: native numbering below 256, standard Unicode numbering above 255. Before converting between native-Unicode and standard Unicode numbering, check what the producer returns and the consumer accepts; names containing `uni` do not establish the representation. Read the reference's character representation contracts for character-handling changes.
3. Check `README.*`, `hints/`, `Cross/`, and platform directories before changing conditional code.
4. Add tests or porting checks that exercise the portability contract where possible.
5. Route configure/build-system changes through `perl-configure-build-system`.

Read [references/core-portability.md](references/core-portability.md) for docs, files, risks, tests, and searches.
