# Two independent redesigns of the diagnostic class hierarchy

Yves asked for the class hierarchy to be redesigned from scratch, by two
agents from different vendors working independently from the same brief,
before any reconciliation. These are their unedited outputs, written on
2026-12-15 against `xperl/main` at `9e398b8e72`.

- [BRIEF.md](BRIEF.md) is the common brief both received. The absolute
  paths in it are the workspace paths they were given.
- `tree-summary.txt` holds the facts about today's tree that both
  started from. `tree-summary.pl` and `tree-dump.pl` produced them.
- [../hierarchy-fable/](../hierarchy-fable/design.md) is the design by
  Claude Fable.
- [../hierarchy-codex/](../hierarchy-codex/design.md) is the design by
  Astra, run in Codex, which placed it there itself.

Each design directory has the design, its sources, Graphviz diagrams with
rendered SVGs, and a Perl script that maps today's classes onto the
proposed tree. Section 12 of the
[exception model proposal](../../exception-model-proposal.md) presents
the outcome. Each designer also reviewed the other's design, and its
response sits beside its own design. The two designers then reconciled
them by taking turns into
[the final design](../hierarchy-final/design.md), which Yves has
confirmed.
