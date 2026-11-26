# 3. Use GRDB (SQLite) for the local store

Date: 2026-11-26

## Status

Accepted

## Context

Pilothouse must show content instantly at launch from cache, then apply differential updates (ROADMAP §4.4, target: cold launch to content in under 600 ms). It must handle large libraries (10,000+ movies, 500 shows, 5,000 albums), hold the cross-service relationships of the MediaGraph, and queue actions made offline to replay later. The store lives in `PilothouseKit`, which must also build and be tested on Linux in CI (ROADMAP §4.1, §14.4).

Options considered (ROADMAP §16):

- **SwiftData**: first-party and integrated with SwiftUI, but Apple-only (no Linux), with less predictable performance and less control over queries, indexes and migrations at this scale.
- **GRDB (SQLite)**: a mature Swift wrapper over SQLite with explicit migrations, observation, and good performance; works on Linux with the system SQLite.

## Decision

Use **GRDB 7** over SQLite as the local store in `PilothouseKit` (`LocalStore`).

- Schema changes go through `DatabaseMigrator`; shipped migrations are never edited, only added.
- The first schema holds a JSON cache keyed by (service instance, resource key) with an update timestamp, a queue of pending actions, and preferences. Richer tables (MediaGraph entities and relationships) are added by later migrations.
- Artwork is not stored in SQLite; it lives in a disk cache with sized variants.
- Tests use an in-memory database.

## Consequences

- Predictable performance and full control over indexes and queries at 10,000+ items.
- `PilothouseKit` stays portable: Linux CI installs `libsqlite3-dev` and runs the store tests.
- We write and maintain explicit migrations, and the app layer adapts GRDB observation to SwiftUI itself instead of using SwiftData's automatic integration.
- Adds a third-party dependency (MIT licensed), pinned through Swift Package Manager.
