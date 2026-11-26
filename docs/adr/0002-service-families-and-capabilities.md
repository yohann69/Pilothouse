# 2. Organise services into families with declared capabilities

Date: 2026-11-26

## Status

Accepted

## Context

Pilothouse 1.x supported five products (Radarr, Sonarr, Seerr, Prowlarr, qBittorrent), each with its own hand-written screens. Roadmap 2.0 targets "every stack" (ROADMAP §3): several media servers, download clients of two protocols, indexer managers, subtitle, request, maintenance and statistics tools, in three support tiers. Writing product-specific UI for each would not scale, would make the UI inconsistent between products that do the same job, and would make community providers expensive to add.

Products that play the same role expose broadly the same operations (pause, resume, set limits and categories for every download client; library, queue, history and search for every \*arr), but each has gaps and extras: sequential download exists in qBittorrent, Deluge and Transmission but not in SABnzbd; only some clients support RSS or per-file priorities; features appear and change across versions.

## Decision

- Every product belongs to a **service family** (`ServiceFamily`: media server, movies, shows, music, books, subtitles, requests, indexers, torrent client, usenet client, maintenance, statistics, host). Torrent and usenet clients share one download-client UI.
- Each family has a **protocol** in `PilothouseKit` with the common verbs, mapped by each provider to its product's API ("same verbs everywhere").
- Each **provider** (one product, `ServiceKind`) implements one or more family protocols and declares its default and discovery ports and its `AuthStyle` (API key header or query, form login, Basic, interactive sign-in).
- Providers declare **capabilities**: a typed option set plus supported version ranges, possibly refined at runtime from the detected version.
- **The UI reads capabilities, never product names.** Sections, cards, columns and actions appear only when a connected service declares them. A product-only feature becomes a capability, not a `kind == .x` check.
- `ProviderRegistry` lists the implemented providers and performs connection tests; any number of instances of each product can be configured.

Implementation status: `ServiceFamily`, `ServiceKind`, `AuthStyle` and `ProviderRegistry` exist; the family protocols and capability sets are being introduced during milestone M0, and the 1.x clients are migrated onto them.

## Consequences

- A new provider for an existing family gets the family's whole UI without UI code (ROADMAP §14.3), which keeps community contributions small.
- Behaviour is consistent across products of a family, and the sidebar and dashboard adapt to the user's actual stack.
- Family protocols must be designed carefully up front; a too-narrow protocol pushes features into capabilities, a too-wide one forces providers to stub methods.
- Capability and version-range declarations need tests (contract tests against recorded fixtures, container tests in CI) so the UI does not offer actions a server cannot perform.
- Some product-specific depth (for example qBittorrent's advanced libtorrent options) still needs dedicated screens; these are gated by capabilities as well.
