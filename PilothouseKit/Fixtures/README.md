# Fixtures

Recorded, anonymized API responses for every supported product, replayed by a tiny local server. They let the
provider contract tests, UI previews and screenshots run without anybody's real server or personal data.

```
Fixtures/
  privacy-denylist.sha256     SHA-256 of real names from recordings (torrents, indexers, trackers); checked by the privacy test
  standard/                   anonymized recording of a small real stack (Radarr, Sonarr, Prowlarr, Seerr, qBittorrent)
  empty/                      the same endpoints for a freshly installed stack: no media, torrents, requests or history
  huge/                       generated at serve time from a seed: 10,000 movies, 500 series, 1,000 torrents
  errors/                     the standard recordings with injected 401 / 500 / 404 / timeout / malformed JSON
```

Each dataset has a `manifest.json` and one directory per service holding `routes.json` (method, path, normalized
query, status, content type) and `bodies/`. A service entry may point at another dataset's directory
(`"dir": "../standard/radarr"`), add `faults`, a `delayMs` or a procedural `generator`.

The tooling is the `pilothouse-fixtures` executable (library code in `Sources/PilothouseFixtures`). Run it from
`PilothouseKit/`:

```bash
swift run pilothouse-fixtures help
```

## Serve

```bash
swift run pilothouse-fixtures serve --dataset Fixtures/standard
#   radarr       http://127.0.0.1:17878
#   sonarr       http://127.0.0.1:18989
#   prowlarr     http://127.0.0.1:19696
#   seerr        http://127.0.0.1:15055
#   qbittorrent  http://127.0.0.1:18080
```

- Binds to `127.0.0.1` only. Any API key works; qBittorrent accepts any login.
- `--base-port 27000` puts the services on 27000…27004 (radarr, sonarr, prowlarr, seerr, qbittorrent) instead of the manifest ports.
- `--only radarr,seerr` serves a subset. `--delay 400` adds latency to every response.
- `--fault 401`, `--fault '/api/v3/movie*=500'`, `--fault timeout`, `--fault malformed`, `--fault reset` inject errors
  (repeatable; `<glob>=` limits a fault to matching paths). A single request can ask for one with the
  `X-Fixture-Fault: 500` header, and for latency with `X-Fixture-Delay: 2000`.
- Dates are re-based at load time from the manifest `anchor` to now, so "added 2 days ago" and calendars stay
  realistic forever (`--no-rebase` disables it).

Matching rules, in order: exact method + path + normalized query (auth parameters such as `apikey` and
`X-Plex-Token` are ignored, parameter order is ignored); the same without paging, sorting and date-window
parameters; `/<collection>/<id>` taken from the recorded collection; a recorded `query: "*"` route for the path;
a glob path (`/api/v1/movie/*/recommendations`). Unknown GETs answer 404 with a JSON message; writes are accepted and
echoed but never persisted. qBittorrent `sync/maindata?rid=0` returns the full snapshot with `rid: 1`; any later
`rid=N` returns the empty delta `{"rid": N+1}`.

From Swift (tests, previews):

```swift
let dataset = try FixtureDataset.load(URL(fileURLWithPath: "Fixtures/standard"))
let cluster = FixtureCluster(dataset: dataset)
try await cluster.start(randomPorts: true)
let radarr = RadarrClient(config: ServiceConfig(kind: .radarr, url: cluster.url(.radarr)!, apiKey: "any"))
```

`FixtureContractTests` does exactly this for `standard`, `empty`, `errors` and `huge` with the real clients.
The server needs Network.framework (macOS); the recorder, anonymizer, generators and `FixtureEngine` build on Linux too.

### In the app

Run the server, then launch the app with `PILOTHOUSE_FIXTURES=<base port>`:

```sh
swift run --package-path PilothouseKit pilothouse-fixtures serve --dataset PilothouseKit/Fixtures/standard --base-port 27000
open --env PILOTHOUSE_FIXTURES=27000 build/DD/Build/Products/Debug/Pilothouse.app
```

The app then uses in-memory connections to 127.0.0.1:27000…27004 (Radarr, Sonarr, Prowlarr, Seerr, qBittorrent) and
never reads or writes your saved connections, so screenshots and UI tests never touch a real library.

## Record

Recording talks to **your own** server, GET requests only (the same read-only endpoints the clients use, listed in
`EndpointCatalog` in `Recorder.swift`), and writes **raw** responses that still contain keys, names and addresses.
Keep them outside the repository and delete them once anonymized.

```bash
RAW=$(mktemp -d)
export PILOTHOUSE_APIKEY=…                      # keeps the key out of your shell history
swift run pilothouse-fixtures record --kind radarr   --url http://radarr.lan:7878   --out "$RAW"
swift run pilothouse-fixtures record --kind sonarr   --url http://sonarr.lan:8989   --out "$RAW"
swift run pilothouse-fixtures record --kind prowlarr --url http://prowlarr.lan:9696 --out "$RAW"
swift run pilothouse-fixtures record --kind seerr    --url http://seerr.lan:5055    --out "$RAW"
swift run pilothouse-fixtures record --kind qbittorrent --url http://qbit.lan:8080 --username u --password p --out "$RAW"
```

Per-item endpoints (movie files, episodes, torrent properties/files/trackers/peers, Seerr media pages) are discovered
from the list responses. `record --kind seerr` also fetches the public TMDB pages of every catalog title through Seerr
(`seerr-catalog/`), which the anonymizer uses to build discover rows, search results and media pages.

## Anonymize

```bash
swift run pilothouse-fixtures anonymize --raw "$RAW" --out Fixtures/mydataset --secrets-env PILOTHOUSE_APIKEY
swift run pilothouse-fixtures check            # privacy scan of the whole Fixtures tree
rm -rf "$RAW"
```

The anonymizer processes all services of a recording together so ids stay consistent across them:

- Every movie and series is replaced by an entry of the built-in `SyntheticCatalog` (100 well-known films and 39 series
  with their real public TMDB / TVDB / IMDb ids and TMDB artwork paths, generic one-line overviews). The same original
  title maps to the same catalog entry in Radarr, Sonarr, Seerr, Prowlarr and qBittorrent.
- Torrent and release names are regenerated from the synthetic title plus the original quality tokens
  (`The.Matrix.1999.2160p.UHD.BluRay.x265-SYNTH`); info hashes become stable synthetic hashes.
- API keys, tokens, passwords, cookies, e-mails, user names and display names, avatars, Plex ids, IP addresses,
  hostnames, user parts of paths, tracker URLs, private indexer names, categories and tags are replaced; logs, issue
  comments and search queries are regenerated.
- Dates move so that the recording instant lands on the manifest anchor (2026-01-01). JSON shapes and types are kept,
  so the real clients decode the result.
- The run fails if any recorded sensitive string survives, and appends the SHA-256 of the recording's torrent,
  release, indexer and tracker names to `privacy-denylist.sha256` (never user names, addresses or keys: short values
  like those could be brute-forced from a hash; the generic rules below catch them).

**Review the diff anyway** before committing.

`FixturePrivacyTests` fails if the tree contains a private LAN address (192-168 range), any 32-hex string, an at sign
(outside Markdown), the banned literals listed in `PrivacyScanner.bannedLiterals` (maintainer name, mail domain, Plex
avatar URLs), or any string whose hash is in the denylist. This README deliberately avoids spelling them out.

## Add a dataset

1. Create `Fixtures/<name>/manifest.json`:
   ```json
   { "name": "slow", "anchor": "2026-01-01T00:00:00Z",
     "services": [ { "kind": "radarr", "port": 17878, "dir": "../standard/radarr", "delayMs": 1500 } ] }
   ```
2. Reuse recorded directories with `../<dataset>/<kind>`, record new ones, or derive them:
   `swift run pilothouse-fixtures derive-empty --from Fixtures/standard --out Fixtures/empty` rebuilds `empty`.
3. Procedural data goes in `Generators.swift` (see `HugeGenerator`) and is selected with
   `"generator": { "name": "huge", "seed": 360, "movies": 10000 }`. Generated items copy the shape of the first
   recorded item of the service's `dir`, so keep a recorded directory next to a generator.
4. Add the dataset name to `everyDatasetHasAManifest` and a contract test for what it is meant to exercise.

## Add a provider's endpoints

1. Add the kind to `FixtureKind` (default port, `ServiceKind`).
2. List its read-only endpoints in `EndpointCatalog.endpoints(for:)`, mirroring the client's GET calls with the same
   query parameters; add per-item discovery to `Recorder.record()` when the client fetches items by id.
3. Teach `Anonymizer` its structures: where media ids and titles live, which fields are free text, which hold
   names, hosts or secrets. Add a case to `AnonymizerTests` with a fake raw response full of personal data.
4. Record, anonymize, run `swift test --filter Fixture`, and add contract tests that call every client method
   against `standard`, `empty` and `errors`.
