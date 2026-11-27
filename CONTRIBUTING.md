# Contributing to Pilothouse

Thanks for helping. Pilothouse is a native macOS client for media servers (Plex, Jellyfin, Emby) and the self-hosted \*arr stack. It is MIT licensed and built in the open: the plan lives in [`docs/ROADMAP.md`](docs/ROADMAP.md), decisions in [`docs/adr/`](docs/adr/), and supported versions in [`docs/compatibility.md`](docs/compatibility.md).

By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md). Security issues go through [SECURITY.md](SECURITY.md), never public issues.

## Contents

1. [Development setup](#development-setup)
2. [Architecture tour](#architecture-tour)
3. [Coding style](#coding-style)
4. [Adding a provider](#adding-a-provider)
5. [Tests, fixtures and snapshots](#tests-fixtures-and-snapshots)
6. [Commits and pull requests](#commits-and-pull-requests)

---

## Development setup

**Requirements**

- macOS 26 (Tahoe) or later, Apple silicon recommended
- Xcode 26 or later (Swift 6.2 toolchain)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- Optional: Docker (Docker Desktop, OrbStack or Colima) to run the container integration tests

**Build the app**

```bash
git clone https://github.com/yohann69/Pilothouse.git
cd Pilothouse
xcodegen generate                 # regenerates Pilothouse.xcodeproj from project.yml
open Pilothouse.xcodeproj         # then Run (⌘R) the "Pilothouse" scheme
```

Command line build, without signing:

```bash
xcodebuild -project Pilothouse.xcodeproj -scheme Pilothouse -configuration Debug \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

`project.yml` is the source of truth for the Xcode project. Edit it (not the `.xcodeproj`) when adding targets, settings or resources, then run `xcodegen generate` again.

**Run the tests**

```bash
cd PilothouseKit
swift build
swift test                                    # everything; live and container suites skip themselves
swift test --filter "MediaGraph|LocalStore"   # fast unit suites only
```

Three kinds of suites exist today:

| Suite | Runs when | Needs |
| --- | --- | --- |
| Unit (`MediaGraph`, `LocalStore`, `Backup import` parsing helpers) | Always | Nothing |
| Live (`… live`, `Network discovery`) | An nzb360 backup is found (`PILOTHOUSE_BACKUP=/path/to/backup`) | Your own servers; every write is reverted |
| Container integration (`ContainerIntegrationTests`) | `PILOTHOUSE_CI_CONTAINERS=1` | Docker containers started by `Scripts/ci/bootstrap-services.sh` |

Run the container suite locally:

```bash
Scripts/ci/bootstrap-services.sh start              # starts throwaway containers and writes .build/ci-services.env
set -a; . ./.build/ci-services.env; set +a
(cd PilothouseKit && swift test --filter Integration)
Scripts/ci/bootstrap-services.sh stop               # removes containers and their volumes
```

`PILOTHOUSE_CI_SERVICES="radarr sonarr prowlarr qbittorrent"` limits which containers start. The script uses unusual host ports (17878, 18989, 19696, 18080…) so it does not collide with a real stack on the same machine.

**Never commit** a backup, a `services.json`, the CI env file, or any API key, hostname or IP address from your own network. `.gitignore` covers the usual suspects; double-check your diff anyway.

---

## Architecture tour

```
PilothouseKit/                       Swift package
 ├─ Sources/PilothouseKit            networking, providers, MediaGraph, store (no UI; builds on Linux)
 │   ├─ Core                         HTTPClient, ServiceConfig, ServiceKind / ServiceFamily / AuthStyle, JSON
 │   ├─ Providers/ProviderRegistry   which products are implemented + connection tests
 │   ├─ Arr, Radarr, Sonarr, …       one folder per product (moving to Providers/<Product>)
 │   ├─ Graph/MediaGraph             one identity per title across services
 │   ├─ Store/LocalStore             GRDB (SQLite) cache, pending actions, preferences
 │   ├─ Discovery                    subnet scan and HTTP fingerprints
 │   └─ Backup                       nzb360 backup importer
 ├─ Sources/PilothouseUI             design system: tokens, components, motion (macOS only)
 └─ Tests/PilothouseKitTests         Swift Testing suites
App/                                 the SwiftUI app (modes, features, player)
Scripts/                             tooling (icon renderer, CI bootstrap)
```

### Families → providers → capabilities → UI

Pilothouse never builds screens for a *product*. It builds them for a **family**:

1. **Family** (`ServiceFamily`): the role a service plays (media server, movies, shows, music, subtitles, requests, indexers, torrent client, usenet client, maintenance, statistics, host). Each family has a protocol with the common verbs (for download clients: pause, resume, set limits, set category, delete with or without data…).
2. **Provider**: one product (`ServiceKind`) implementing one or more family protocols, for example `qbittorrent` implements the torrent-client family. Providers know their default port, discovery ports and `AuthStyle` (API key header or query, form login, Basic, sign-in token).
3. **Capabilities**: each provider declares a typed option set (plus supported version ranges) of what it can do: sequential download, RSS, per-file priorities, interactive search…
4. **UI**: sections, cards, columns and actions appear only when a connected provider declares the matching capability. The UI reads capabilities, never product names. A new download client gets the whole download UI for free.

See [ADR 0002](docs/adr/0002-service-families-and-capabilities.md). `ServiceFamily`, `ServiceKind`, `AuthStyle` and `ProviderRegistry` exist today; the family protocols and capability sets are being introduced during milestone M0, so check the latest `main` before starting a provider.

### MediaGraph

`MediaGraph` joins the same title across services through external IDs (TMDB, TVDB, IMDb, MusicBrainz) that Plex GUIDs, Jellyfin/Emby `ProviderIds`, the \*arrs and Seerr all expose. A `MediaEntity` carries its media-server item, its Radarr/Sonarr/Lidarr ids, Bazarr item, Seerr request and active downloads, so a title page can show its whole life in one place. Joins are type-safe (a movie never merges with a show) and updated incrementally.

### LocalStore

`LocalStore` is a small GRDB (SQLite) database: a JSON cache keyed by (service instance, resource), a queue of pending actions to replay when the network returns, and preferences. The app shows the cached state instantly at launch, then refreshes. Migrations are registered in `LocalStore`'s `DatabaseMigrator`; never edit a shipped migration, add a new one. See [ADR 0003](docs/adr/0003-grdb-local-store.md).

### PilothouseUI tokens

`PilothouseUI` holds the design system (ROADMAP §10–11): `Space` (4-pt grid), `Radius` (concentric radii), `TextStyle`, glass and material rules, elevation, motion tokens and shared components. Feature code in `App/` composes these; it does not invent values.

---

## Coding style

- **Swift 6 language mode with strict concurrency.** No `@unchecked Sendable` or `nonisolated(unsafe)` without a comment explaining why it is safe. Prefer actors, `Mutex` (Synchronization) and value types.
- **The app target is `MainActor` by default** (`SWIFT_DEFAULT_ACTOR_ISOLATION`). Put networking and heavy work in `PilothouseKit`, not in views.
- **`PilothouseKit` stays UI-free and Linux-buildable.** Guard Apple-only APIs with `#if canImport(…)` and keep a Linux path (it is checked by CI).
- **No ad-hoc paddings, radii, fonts or colours in feature code.** Use `Space`, `Radius`, `TextStyle` and the semantic colours from `PilothouseUI`. If a token is missing, add it to `PilothouseUI` in the same PR and explain why.
- **Apple design language first:** system controls, SF Symbols, system materials, Liquid Glass for navigation and controls only (never over artwork).
- **Every action is visible:** a control, a context-menu item and a menu command; a shortcut when frequent.
- **Accessibility and motion:** VoiceOver labels on icon-only controls, keyboard operation, and a Reduce Motion alternative for every custom animation.
- **Localization:** user-facing strings go through the String Catalog. English and French ship first.
- **Privacy:** no telemetry, no third-party analytics, no logging of keys or tokens. Redact before you log.
- Keep functions small, names explicit, and comments for the *why*. Match the surrounding formatting.

---

## Adding a provider

This is the main contribution path (ROADMAP §14.3). Standard features need **no UI code**.

1. **Implement the family protocol(s)** in `PilothouseKit/Sources/PilothouseKit/Providers/<Product>/`, using `HTTPClient` for transport (it already handles fallback URLs, custom headers and strict query encoding). Add the product to `ServiceKind` if it is not there, with its family, default and discovery ports and `AuthStyle`.
2. **Declare capabilities and supported version ranges**, and register the provider in `ProviderRegistry` (`implemented` and `test(_:)`, which must return a `ConnectionInfo` with the product and version).
3. **Add discovery fingerprints** in `Discovery/`: usual ports, an unauthenticated endpoint that identifies the product, Bonjour types where available.
4. **Record and anonymize fixtures** of the API responses you rely on (see below). No real titles from private libraries, no IPs, hostnames, user names or keys.
5. **Add contract tests** against those fixtures, and a container to `Scripts/ci/bootstrap-services.sh` plus a case in `ContainerIntegrationTests` if a Docker image exists.
6. **Update [`docs/compatibility.md`](docs/compatibility.md)** with the tested versions, auth styles and known limitations.

The UI picks the provider up through its family and capabilities. If a product has a feature no other member of its family has, add a capability for it rather than checking the product name.

---

## Tests, fixtures and snapshots

We use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`).

| Level | Where | Notes |
| --- | --- | --- |
| Unit | `PilothouseKit/Tests` | Decoding, MediaGraph joins, store, formatting. Fast, no network. |
| Provider contract | `PilothouseKit/Tests` + fixtures | Each provider against each recorded product version. |
| Live | `LiveServerTests.swift` | Opt-in against your own servers; reversible writes only. |
| Container integration | `ContainerIntegrationTests.swift` | Fresh Docker containers in CI (nightly and on demand). |
| Snapshots | App test target | Every screen across the size, appearance and state matrix. |

### Fixtures

Fixtures are recorded API responses replayed by a local mock server, so provider tests and screenshots are fast, deterministic and privacy-safe. They live in [`PilothouseKit/Fixtures`](PilothouseKit/Fixtures/README.md) (datasets `standard`, `empty`, `huge`, `errors`) and are handled by the `pilothouse-fixtures` tool (`swift run pilothouse-fixtures help`):

1. `record` your own server for the product and version you want to cover (GET only; raw output stays outside the repository).
2. `anonymize` the recording: titles become entries of a public synthetic catalog, and IPs, hostnames, user names, paths, torrent and indexer names and keys are replaced. Review the output anyway; `FixturePrivacyTests` must pass.
3. `serve` a dataset locally, and add contract tests to `FixtureContractTests` that run the real client against it.

Data sets to cover where relevant: empty, small, huge, long titles, RTL and CJK text, and errors (401, 404, timeouts, malformed JSON).

### Snapshot tests

Snapshot tests render each screen across window sizes, light/dark, Reduce Transparency, Increase Contrast, states (empty, loading, error, filled, huge) and languages, then compare with versioned reference images. Once the snapshot suite is in place:

- Run it from Xcode or `xcodebuild test`; a visual change fails the test and writes the new image next to the reference.
- If the change is intended, re-record the references (the suite will expose a record switch) and commit them **in the same PR**, so reviewers see the before and after.
- Screenshots and snapshots are generated only from fixtures, never from a real library.

---

## Releasing

Releases are built locally on a Mac, never in a cloud build service:

```bash
Scripts/release/build-release.sh 2.0
```

The script builds the Release app, zips it to `build/release/Pilothouse-<version>.zip` for a GitHub Release, and writes the Homebrew cask (`build/release/pilothouse.rb`) with the zip's checksum, ready to copy into the tap's `Casks/` folder.

Without a Developer ID the app is ad-hoc signed, and users clear the quarantine flag as the README explains. With one, set `SIGN_IDENTITY="Developer ID Application: …"`, `TEAM_ID`, and `NOTARY_PROFILE` (a keychain profile created once with `xcrun notarytool store-credentials`): the script then signs with the hardened runtime, notarizes and staples.

## Commits and pull requests

### Commit convention

We use [Conventional Commits](https://www.conventionalcommits.org/). Changelogs and versions are generated from them.

```
<type>(<optional scope>): <summary in the imperative, lower case, no period>

<optional body: what and why>

<optional footer: Closes #123, Refs PLAY-A3, BREAKING CHANGE: …>
```

Types: `feat`, `fix`, `perf`, `refactor`, `docs`, `test`, `build`, `ci`, `chore`, `style`, `revert`.
Scopes are usually a family, provider or area: `feat(sabnzbd): …`, `fix(player): …`, `ci(linux): …`.
Reference roadmap IDs (for example `STACK-4`, `PLAY-S5`) in the body or footer.

### Pull requests

- One topic per PR; keep it reviewable. Open a draft early for larger work, and link the issue or roadmap ID.
- Fill in the PR template checklist. In short:
  - [ ] Builds on macOS (`xcodebuild`) and `PilothouseKit` builds on Linux
  - [ ] Tests added or updated, and `swift test` passes
  - [ ] Snapshots re-recorded for intended visual changes
  - [ ] Accessibility: VoiceOver labels, keyboard operation, contrast
  - [ ] Reduce Motion and Reduce Transparency respected
  - [ ] New strings localized (English and French)
  - [ ] Only `PilothouseUI` tokens in feature code
  - [ ] No personal data, keys, hostnames or IPs in code, fixtures or screenshots
  - [ ] `docs/compatibility.md` updated when provider support changes
- CI must be green. Maintainers squash-merge with a Conventional Commit title.

Questions? Open a [Discussion](https://github.com/yohann69/Pilothouse/discussions).
