# Compatibility matrix

Every product Pilothouse supports or plans to support (ROADMAP §3), its family and tier, its status, the versions it is tested against, and how it authenticates.

- **Tier:** 1 = fully supported, 2 = supported, 3 = community / later (ROADMAP §3).
- **Status:** *Supported* means a provider ships in the current build. *Planned (Mx)* refers to the milestone in ROADMAP §15.
- **Minimum tested version:** the oldest version a provider has been verified against. Older versions may work but are not tested. Nightly CI also runs the container-tested products against their latest linuxserver.io image.
- **Auth styles:** as modelled by `AuthStyle` in `PilothouseKit` (header or query API key, form login with cookies, HTTP Basic, interactive sign-in). Every product also accepts custom headers (reverse-proxy auth such as Authelia, Authentik or Cloudflare Access), URL bases, a fallback URL, and HTTPS with self-signed certificates when allowed per connection.

## Matrix

| Product | Family | Tier | Status | Minimum tested version | Auth styles | CI container |
| --- | --- | --- | --- | --- | --- | --- |
| **Radarr** | Movies | 1 | ✅ Supported | 7.0.3 | API key (`X-Api-Key` header) | Yes |
| **Sonarr** | Shows | 1 | ✅ Supported | 4.0.20 | API key (`X-Api-Key` header) | Yes |
| **Prowlarr** | Indexer manager | 1 | ✅ Supported | 3.0.2 | API key (`X-Api-Key` header) | Yes |
| **Seerr** (Jellyseerr / Overseerr lineage) | Requests | 1 | ✅ Supported | 3.5.2 | API key (`X-Api-Key` header) | — |
| **qBittorrent** | Torrent client | 1 | ✅ Supported | 5.2.4 (WebAPI 2.15.1) | Form login (cookie session); none when the WebUI bypasses auth for the subnet | Yes |
| Plex | Media server | 1 | Planned (M1) | — | Sign-in (plex.tv PIN → token) | — |
| Jellyfin | Media server | 1 | Planned (M1) | — | Sign-in (username/password or Quick Connect → token) | Planned |
| Emby | Media server | 2 | Planned (M1, P1) | — | Sign-in (username/password → token) | — |
| Kodi | Media server (remote control) | 3 | Planned (community / later) | — | Basic (JSON-RPC) | — |
| Multiple Radarr / Sonarr instances (4K, anime…) | Movies / Shows | 2 | ✅ Supported | Same as Radarr / Sonarr | Same as Radarr / Sonarr | — |
| Whisparr-style forks | Movies / Shows | 3 | Planned (community / later) | — | API key (`X-Api-Key` header) | — |
| Lidarr | Music | 1 | Planned (M5) | — | API key (`X-Api-Key` header) | Started, no tests yet |
| Readarr (existing installs; retired upstream) | Books / audiobooks | 2 | Planned (later) | — | API key (`X-Api-Key` header) | — |
| Audiobookshelf | Books / audiobooks | 3 | Planned (community / later) | — | API token (Bearer) | — |
| Kavita | Books / audiobooks | 3 | Planned (community / later) | — | API key / JWT | — |
| Komga | Books / audiobooks | 3 | Planned (community / later) | — | Basic or API key | — |
| Bazarr | Subtitles | 1 | Planned (M5) | — | API key (`X-API-KEY` header) | Started, no tests yet |
| Ombi | Requests | 3 | Planned (community / later) | — | API key (`ApiKey` header) | — |
| Jackett | Indexer manager | 2 | Planned (M3) | — | API key (`apikey` query) | — |
| NZBHydra2 | Indexer manager | 3 | Planned (community / later) | — | API key (`apikey` query) | — |
| Transmission | Torrent client | 2 | Planned (M3) | — | Basic + CSRF session ID (`X-Transmission-Session-Id`) | Started, no tests yet |
| Deluge | Torrent client | 2 | Planned (M3) | — | Form login (Web UI JSON-RPC, cookie session) | Started, no tests yet |
| rTorrent / ruTorrent | Torrent client | 3 | Planned (M3, P1) | — | Basic (XML-RPC) | — |
| Aria2 | Torrent client | 3 | Planned (community / later) | — | RPC secret token | — |
| SABnzbd | Usenet client | 1 | Planned (M3) | — | API key (`apikey` query) | Started, no tests yet |
| NZBGet | Usenet client | 2 | Planned (M3) | — | Basic (JSON-RPC) | Started, no tests yet |
| Maintainerr | Library maintenance | 1 | Planned (M6) | — | API key (`X-Api-Key` header) | — |
| Janitorr | Library maintenance | 3 | Planned (community / later) | — | — | — |
| Huntarr | Library maintenance | 3 | Planned (community / later) | — | — | — |
| Tautulli | Statistics | 1 | Planned (M7) | — | API key (`apikey` query) | — |
| Jellystat | Statistics | 2 | Planned (M7) | — | API token (`x-api-token` header) | — |
| FlareSolverr (via Prowlarr) | Helpers | 1 | Planned (M3) | — | Configured through Prowlarr | — |
| cross-seed (status) | Helpers | 1 | Planned (M6, P2) | — | API key | — |
| Autobrr (status) | Helpers | 2 | Planned (M6, P2) | — | API key (`X-API-Token` header) | — |
| Unpackerr (status) | Helpers | 2 | Planned (later) | — | — | — |
| Recyclarr / TRaSH Guides import | Helpers | 3 | Planned (M5, P2) | — | n/a (imports into Radarr / Sonarr) | — |
| Docker / Portainer | Host | 2 | Planned (later, P2) | — | API key (`X-API-Key` header) | — |
| Unraid | Host | 2 | Planned (later, P2) | — | API key | — |
| TrueNAS | Host | 3 | Planned (community / later) | — | API key (Bearer) | — |
| Synology | Host | 3 | Planned (community / later) | — | Session login | — |

"Planned (community / later)" covers Tier 3 and helper integrations that have no milestone yet in ROADMAP §15; contributions are welcome (see [CONTRIBUTING.md](../CONTRIBUTING.md#adding-a-provider)). Auth styles for planned products describe the product's API and may be refined when the provider is written.

## Known limitations

- **Self-signed certificates** are only accepted when *Allow invalid certificates* is enabled for that connection.
- **Seerr** is tested against the Seerr lineage (Jellyseerr / Overseerr share the API); features that exist in only one fork may be missing.
- **qBittorrent 5** renamed pause/resume to stop/start (WebAPI 2.11); Pilothouse detects the WebAPI version and uses the right verbs.
- **qBittorrent on Linux (PilothouseKit only):** swift-corelibs-foundation does not keep the WebUI session cookie, so authenticated calls fail after login. This affects only the Linux CI build of `PilothouseKit`, not the macOS app, and is tracked as a known issue in `ContainerIntegrationTests`.
- **Prowlarr / Radarr / Sonarr API key discovery** only works when the service exposes it, i.e. when authentication is disabled for local addresses.

## How versions are tested

| Source | What runs | When |
| --- | --- | --- |
| Live suites (`LiveServerTests.swift`) | Full read and reversible write tests against a maintainer's own servers | Before releases |
| Container integration (`ContainerIntegrationTests.swift`) | Connection test of each provider against fresh linuxserver.io containers | Nightly (latest images) and on demand |
| Provider contract tests (fixtures) | Decoding of recorded responses for each product version | Every push (as fixtures land, M0) |

To report a version that works or breaks, open an issue with the product, version and what you tried.
