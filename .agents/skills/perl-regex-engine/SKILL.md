---
name: perl-regex-engine
description: "Use when changing or analyzing Perl regex internals: regcomp/regexec, regnodes, optimizer/study logic, tries, ANYOF/EXACT handling, regex generated files, regex debug output, or t/re tests."
---

# Perl Regex Engine

Regex internals are high-risk. Separate compile-time behavior, execution behavior, optimizer behavior, generated node metadata, and user-visible semantics before editing.

Regex property lists and folding APIs normally use native-Unicode code points:
native numbering below 256 and standard Unicode numbering above 255. Do not
insert `UNI_TO_NATIVE()` between native-Unicode interfaces, including iteration of
`PL_HasMultiCharFold` followed by `to_uni_fold()`. Read the reference's folding
and representation guidance when changing character conversions or fold tests.

## Character-set rules

Perl also runs on EBCDIC. There the native code of every character below
256 is different, a different set of bytes is UTF-8 invariant, and every
UTF-8 encoded character has different bytes. Patches and tests written from
ASCII bit patterns are the usual mistake in this area. These rules draw on
Karl Williamson's review of
[Perl/perl5 PR #25156](https://github.com/Perl/perl5/pull/25156). The
reference gives the reasoning and worked examples, and says which points
are from that review and which were added from the source.

- Name a character by a literal or mnemonic such as `'A'` or `"\e"`, or
  convert it with `t/charset_tools.pl`. `\N{U+E0}` also makes the pattern
  `/u`, so use it only where that is meant. An escape such as `\xE0` is native byte 0xE0. That is a
  backslash on EBCDIC, not a letter, and it has no case fold.
- Do not assert which regnode a pattern compiles to, or any byte or code
  point number in its dump, in a test that runs on EBCDIC. The optimizer
  chooses between `ANYOF`, `ANYOFM`, `ANYOFR`, the `ANYOFH` variants and
  the rest from the platform's bit patterns. Test what the pattern matches
  on every platform. Skip the representation check when `$::IS_EBCDIC` is
  true.
- Converting the characters cannot make an expected regnode dump
  portable, so do not use it for that.
- Do not write an expected EBCDIC value that nobody has run. Skip the test
  there instead.
- In C, never use `< 0x80` or the high bit to ask whether a byte stands for
  itself in UTF-8. Use `UVCHR_IS_INVARIANT()` or `UTF8_IS_INVARIANT()`. On
  EBCDIC `'a'` is 0x81 and is invariant. Byte 0x41 is NO-BREAK SPACE and is
  not.
- Do not predict EBCDIC results from memory. Run the test on the EBCDIC
  miniperl, as the portability reference describes, and say in the work
  report whether you did.

## Workflow

1. Identify whether the issue is compile, execute, optimize/study, debug display, generated metadata, or public regex API.
2. Read the relevant source files, `pod/perlreguts.pod`, and `pod/perlreapi.pod` for public regex engine API changes.
3. Never hand-edit generated regex headers; edit generator inputs/scripts and regenerate.
4. Add the narrowest regex tests first, then expand for Unicode, locale, thread, or API coverage as needed. Follow the character-set rules above in patterns, subjects, and expected output.
5. Ask for project context before changing behavior whose historical rationale is unclear.

Read [references/regex-engine-map.md](references/regex-engine-map.md) for source maps, generated files, tests, and risk searches.
