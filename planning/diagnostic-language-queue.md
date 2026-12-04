# Diagnostic translation language queue

The bundled packs under `ext/XPerl-DiagPack-*` are `ar cy de en es fa fi fr
he hu is it nl pl pt ru sr tlh tr uk zh`. Serbian (`sr`) uses Cyrillic and
Mandarin Chinese (`zh`) uses Simplified Chinese. To add a pack, follow
"Adding a language pack" in [perlexceptguts](../pod/perlexceptguts.pod).

## Pending native review

Every non-English pack is a machine draft. Imports record their source
provenance, and the packs pass structural and wording checks, but none has
had native linguistic review. Review complete phrases, agreement and
technical vocabulary. Earlier untracked translations remain untracked.

Klingon (`tlh`) keeps English text where the draft was missing or
unsuitable, including the newer declaration-kind cases of the multi
no-match messages. Its vocabulary baseline is the programmer terminology in
[Lingua::tlhInganHol::yIghun](https://metacpan.org/pod/Lingua::tlhInganHol::yIghun),
for example `vay'` for a scalar thing, `vay'mey` for an array and `vay'pu'`
for a hash. That module is a translation reference, not a runtime
dependency. The pack uses only the `other` plural form, because the retained
CLDR integer data has no `tlh` rules.

For Arabic and Persian, review mixed-direction display in HTML and
terminals. Correct Unicode storage does not establish the intended visual
order of punctuation, paths and embedded source syntax.

## Queue

None of these languages has a pack yet. Swedish comes next, then Hindi.
Refine the rest of the order when real translation contexts expose
different requirements.

| Language | Code | Main question |
|---|---|---|
| Swedish | `sv` | Phrase agreement and independent ordinal rules |
| Hindi | `hi` | Devanagari text and agreement |
| Czech | `cs` | Independent Slavic phrase forms |
| Irish | `ga` | Five cardinal categories and contextual forms |
| Scottish Gaelic | `gd` | Four cardinal categories; independent from Irish |
| Korean | `ko` | Technical wording and phrase construction |
| Japanese | `ja` | Whole-sentence reordering and phrase forms |
| Thai | `th` | Technical wording and layout |
| Cantonese | `yue` | Independent wording and phrase construction |

The pack interface accepts two- and three-letter lowercase language codes,
so Cantonese can use `yue`.
