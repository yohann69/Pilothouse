# 1. Record architecture decisions

Date: 2026-11-26

## Status

Accepted

## Context

Pilothouse is becoming an open-source project with outside contributors (ROADMAP §14.1). Decisions such as the local store, the player engines or how services are modelled shape every later change, but today they live only in the roadmap's "Decisions to make" table (§16) and in commit history. Contributors need to know what was decided, why, and what was rejected, without reverse-engineering the code.

## Decision

We record architecturally significant decisions as Architecture Decision Records (ADRs), in the format described by Michael Nygard, in `docs/adr/`.

- One Markdown file per decision, numbered sequentially: `NNNN-short-title.md`.
- Sections: Title, Date, Status, Context, Decision, Consequences.
- Status is one of *Proposed*, *Accepted*, *Deprecated* or *Superseded by NNNN*.
- ADRs are immutable once accepted. A changed decision gets a new ADR that supersedes the old one; the old one only has its status updated.
- An ADR is added in the same pull request as the change it describes, or before it when the decision needs discussion (status *Proposed*).
- When a row of ROADMAP §16 is settled, the outcome is captured as an ADR.

## Consequences

- Decisions and their trade-offs are public and reviewable, in line with the "Transparent" principle (ROADMAP §14.1).
- New contributors can read `docs/adr/` to understand why the code is shaped the way it is.
- Writing an ADR adds a small amount of work to significant changes; trivial or easily reversible choices do not need one.
