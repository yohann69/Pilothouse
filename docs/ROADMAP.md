# Pilothouse — Roadmap 2.0

> **Goal:** make Pilothouse the best way to enjoy *and* run a self-hosted media stack on the Mac.
> - A rich, immersive **media library** with a hybrid, lossless-capable player: tracks, subtitles, HDR.
> - A complete **control room** for the whole \*arr ecosystem and its neighbours.
> - **Open source, for everyone, whatever their stack.** Plex or Jellyfin or Emby; qBittorrent or Transmission or SABnzbd; Prowlarr or Jackett; Lidarr, Bazarr, Maintainerr…
> - Crafted with an **obsessive attention to detail**: Apple design language and Liquid Glass throughout, and bold, smooth motion.
>
> This document defines the *what* and the *why*. Implementation will happen milestone by milestone (§15). Each milestone is closed by the UI quality loop (§13).

**Priorities:** **P0** required for the milestone · **P1** expected · **P2** stretch / idea.
**User stories** are written *"I want … so that …"* and carry a stable ID (e.g. `PLAY-A3`) for issues and PRs.

---

## Contents

1. [Vision and principles](#1-vision-and-principles)
2. [Honest status of v1.1](#2-honest-status-of-v11)
3. [Universal stack: supported services](#3-universal-stack-supported-services)
4. [Architecture](#4-architecture)
5. [Hybrid player](#5-hybrid-player)
6. [Library mode](#6-library-mode)
7. [Manage mode — full parity per service](#7-manage-mode--full-parity-per-service)
8. [Everything connected](#8-everything-connected)
9. [Features no media server has](#9-features-no-media-server-has)
10. [Design language and detail](#10-design-language-and-detail)
11. [Motion system](#11-motion-system)
12. [Innovative ways to display content](#12-innovative-ways-to-display-content)
13. [Quality: tests and the UI refinement loop](#13-quality-tests-and-the-ui-refinement-loop)
14. [Open source](#14-open-source)
15. [Milestones](#15-milestones)
16. [Decisions to make](#16-decisions-to-make)
17. [Risks](#17-risks)

---

## 1. Vision and principles

### Two modes, one app

| | **Library** mode | **Manage** mode |
| --- | --- | --- |
| Purpose | Watch, listen, discover, resume | Run, fix, automate |
| Sources | Media server (Plex, Jellyfin, Emby) + request service for discovery | Every connected \*arr, download client, indexer manager, request and maintenance tool |
| Feel | Immersive: edge-to-edge artwork, minimal chrome, quiet glass | Dense and precise: tables, inspectors, bulk actions |
| Navigation | Home, Movies, Shows, Music, Collections, Playlists, Search | One section per service family, plus Activity, Calendar, System |

Switch modes with a glass segmented control at the top of the sidebar (⌘⇧M). The sidebar morphs between the two navigation sets. **A title page is shared by both modes:** Library puts *Play* forward, Manage reveals Files, History, Releases, Requests, Download and Maintenance tabs on the same page.

**No media server? No problem.** Library mode falls back to browsing Radarr, Sonarr and Lidarr libraries (artwork, metadata, files) with playback disabled. Manage-only users still get a beautiful library.

### Non-negotiable principles

1. **Content first.** Glass is for the navigation and control layer, never on top of artwork.
2. **Coherence over novelty.** Every element uses Apple's design language (SF Pro, SF Symbols, system materials, Liquid Glass, native controls). Innovation happens *within* that language, never against it.
3. **Detail is the product.** Every hover, press, empty state, error, truncation, number and transition is designed (§10).
4. **Motion with meaning.** Bold, smooth, physically-based transitions that explain where things come from and go to (§11).
5. **Everything is connected.** A movie is one object across all services (§8).
6. **Real time over refresh.** Push channels wherever a service offers one.
7. **Nothing hidden.** Every action has a visible control, a context-menu item, a menu-bar command and, when frequent, a shortcut. (Lesson from v1.1: torrent files and per-torrent limits existed but were hard to find.)
8. **Full parity.** Anything you can do in a service's own web UI, you can do in Pilothouse (§7).
9. **Beautiful at every size.** From 900 × 600 to full-screen 6K, nothing overlaps, clips badly, disappears or leaves awkward gaps (§10.6).
10. **Works for everyone.** No assumptions about the user's stack, network or auth setup (§3, §14).

---

## 2. Honest status of v1.1

| Service | Covered | Missing (excerpt) |
| --- | --- | --- |
| **Prowlarr** | List indexers, enable/disable, priority, test, multi-indexer search, grab, history, list apps | **Add indexer** (definition catalog), **edit** (credentials, base URL, categories, tags, app profile, proxy), **delete** (API exists, no UI), indexer proxies (e.g. FlareSolverr), application management, download clients, sync profiles, tags, charts, notifications, settings |
| **Radarr** | Library, detail, automatic and interactive search, add, basic edit, delete, files, history, queue, wanted, calendar, tasks, logs | **Manual import**, blocklist UI, bulk editor, collections, import lists, quality profiles and custom formats, naming, media management, root folders, notifications, backups, updates, credits, alternate titles, rename preview |
| **Sonarr** | Same as Radarr, plus seasons and episodes | Manual import, Season Pass, bulk editor, release profiles, quality profiles, import lists, settings, blocklist, rename preview, scene/absolute numbering |
| **Seerr** | Discover, search, details, request (seasons, 4K, server, profile), request list, approve/decline, issues | Person/studio/network/genre/collection pages, **edit requests**, watchlist, users and quotas, permissions, service settings, notifications, blocklist, media actions |
| **qBittorrent** | Nearly all transfer features, file priorities, trackers, peers, web seeds, options | **RSS** feeds and auto-download rules, **search plugins**, **torrent creator**, IP filter, piece map, per-torrent graphs, advanced libtorrent options |
| **Other services** | — | Plex, Jellyfin, Emby, Lidarr, Bazarr, Maintainerr, Transmission, Deluge, rTorrent, SABnzbd, NZBGet, Jackett, Tautulli and more (§3) |

---

## 3. Universal stack: supported services

Pilothouse is built around **service families**. Each family has a common protocol, so the UI works the same whatever product sits behind it.

| Family | Tier 1 (fully supported) | Tier 2 (supported) | Tier 3 (community / later) |
| --- | --- | --- | --- |
| **Media server** (library + playback) | Plex, Jellyfin | Emby | Kodi (remote control) |
| **Movies / Shows** | Radarr, Sonarr | Multiple instances (4K, anime…) | Whisparr-style forks via the same API |
| **Music** | Lidarr | — | — |
| **Books / audiobooks** | — | Readarr (existing installs; retired upstream) | Audiobookshelf, Kavita, Komga |
| **Subtitles** | Bazarr | — | — |
| **Requests** | Seerr (and its Jellyseerr / Overseerr lineage) | — | Ombi |
| **Indexer manager** | Prowlarr | Jackett | NZBHydra2 |
| **Torrent client** | qBittorrent | Transmission, Deluge | rTorrent / ruTorrent, Aria2 |
| **Usenet client** | SABnzbd | NZBGet | — |
| **Library maintenance** | Maintainerr | — | Janitorr, Huntarr |
| **Statistics** | Tautulli (Plex) | Jellystat (Jellyfin) | — |
| **Helpers** | FlareSolverr (via Prowlarr), cross-seed status | Autobrr, Unpackerr status | Recyclarr / TRaSH guides import |
| **Host** | — | Docker / Portainer, Unraid (container status, restart) | TrueNAS, Synology |

Rules:

- **Capability-driven UI.** Sections, cards, columns and actions appear only when a connected service supports them. For example, "Sequential download" shows for qBittorrent, Deluge and Transmission, but not for SABnzbd.
- **Same verbs everywhere.** Pause, resume, set speed limit, set category or label, delete with or without data: identical UI across download clients, mapped to each client's API.
- **Any number of instances** of every service (already in v1.1).
- **Every auth style:**
  - API key in a header or in the query string;
  - Basic auth;
  - form login with cookies (qBittorrent, Deluge);
  - Transmission's CSRF session ID;
  - token flows (Plex PIN, Jellyfin and Emby username/password or Quick Connect);
  - reverse-proxy headers (Authelia, Authentik, Cloudflare Access);
  - custom URL bases;
  - HTTPS with self-signed certificates, IPv6, `.local` names, Tailscale and ZeroTier hosts.
- **Discovery for every service**: subnet scan on each product's usual ports, Bonjour where available (Plex GDM, Jellyfin UDP discovery), and fingerprinting. API keys are filled in when the service exposes them, as Servarr apps do when authentication is disabled for local addresses.

### Family-specific user stories (new services)

| ID | User story | P |
| --- | --- | --- |
| STACK-1 | I want Pilothouse to **detect my whole stack** on first launch and suggest connecting every service it finds | P0 |
| STACK-2 | I want the sidebar, dashboard and title pages to adapt to **only the services I have** | P0 |
| STACK-3 | I want the same download-client UI whether I use qBittorrent, Transmission, Deluge, rTorrent, SABnzbd or NZBGet | P0 |
| STACK-4 | I want usenet downloads (SABnzbd/NZBGet) alongside torrents: queue, history, post-processing stages, retry, priorities, categories, speed limit, pause for X minutes | P0 |
| STACK-5 | I want Jellyfin and Emby to provide the same Library mode as Plex: home rows, libraries, playback, progress sync, users | P0 |
| STACK-6 | I want **Lidarr**: artists, albums, tracks, wanted, queue, manual import, metadata and quality profiles, add artist, interactive search | P1 |
| STACK-7 | I want **Bazarr**: wanted subtitles for movies and episodes, manual search and download, upload, **sync** (subtitle timing), history, language profiles, provider status | P1 |
| STACK-8 | I want **Jackett** as an alternative to Prowlarr: indexers, search, test | P1 |
| STACK-9 | I want a **Music** section in Library mode (artists, albums, playlists) with gapless playback, lyrics where the server provides them, and Now Playing | P1 |
| STACK-10 | I want **Tautulli / Jellystat** statistics: activity now, history, top content, users, plays over time | P2 |
| STACK-11 | I want container status for my stack (Docker / Portainer / Unraid) and the ability to restart a service that is down | P2 |
| STACK-12 | I want to import **TRaSH Guides** custom formats and quality profiles into Radarr/Sonarr (Recyclarr-style), with a preview diff | P2 |
| STACK-13 | I want cross-seed and Autobrr status shown on the torrents they created | P2 |

---

## 4. Architecture

### 4.1 Packages

```
PilothouseKit (Swift package, no UI)
 ├─ Core          HTTP, auth strategies, JSON, retries, real-time transports
 ├─ Families      Protocols: MediaServer, MovieManager, ShowManager, MusicManager,
 │                SubtitleManager, RequestService, IndexerManager, DownloadClient,
 │                MaintenanceService, StatsService, HostService
 ├─ Providers     One module per product (Plex, Jellyfin, Emby, Radarr, Sonarr, Lidarr,
 │                Bazarr, Seerr, Prowlarr, Jackett, qBittorrent, Transmission, Deluge,
 │                rTorrent, SABnzbd, NZBGet, Maintainerr, Tautulli…)
 ├─ MediaGraph    Cross-service identity (§4.2)
 ├─ Store         Local cache (§4.4)
 └─ Discovery     Network scan, Bonjour, fingerprints
PilothouseUI   Design system: tokens, components, motion (§10–11)
Pilothouse     The app: modes, features, player
```

- **Providers declare capabilities** (a typed option set plus version ranges). The UI reads capabilities, never product names.
- **PilothouseKit builds on Linux** too, except for UI-only parts, so its API tests can run in CI against real service containers (§14.4).

### 4.2 MediaGraph: one identity per title

```
MediaEntity (movie | show | season | episode | artist | album | track)
 ├─ external ids : tmdb, tvdb, imdb, musicbrainz
 ├─ mediaServer  : Plex ratingKey / Jellyfin or Emby item id
 ├─ manager      : Radarr movieId, Sonarr seriesId/episodeId, Lidarr albumId (+ file ids)
 ├─ subtitles    : Bazarr item
 ├─ request      : Seerr mediaId, requestIds
 ├─ downloads    : torrent infoHash / usenet nzo_id (via the *arr queue/history downloadId)
 └─ maintenance  : Maintainerr collection + rule
```

Joined via the external IDs that Plex (`Guid`), Jellyfin/Emby (`ProviderIds`), the \*arrs and Seerr all expose. It is updated incrementally from real-time events.

### 4.3 Real time

| Service | Transport | Fallback |
| --- | --- | --- |
| Plex | WebSocket `/:/websockets/notifications` | Polling |
| Jellyfin / Emby | WebSocket `/socket` | Polling |
| Radarr, Sonarr, Lidarr, Prowlarr | SignalR `/signalr/messages` | Polling |
| qBittorrent | Incremental `sync/maindata` | — |
| Transmission | `torrent-get` with `recently-active` | — |
| Deluge | Event polling (`web.update_ui`) | — |
| SABnzbd / NZBGet | Lightweight polling of queue deltas | — |
| Others | Adaptive polling (fast while visible, slow in background) | — |

### 4.4 Local store and instant launch

- **SQLite via GRDB** (decision in §16) holds metadata and relationships; artwork lives in a disk cache with sized variants.
- Launch shows cached content immediately, then applies differential updates.
- Offline browsing, with queued actions replayed when the network returns (P2).

### 4.5 Navigation, windows, URLs

- A typed `Router` per mode, with state restoration on relaunch.
- **Deep links:** `pilothouse://movie/tmdb/27205`, `pilothouse://play/plex/<key>`, `pilothouse://torrent/<hash>`.
- Multiple windows:
  - the player in its own window;
  - any title page can be detached (⌘-double-click);
  - native window tabs;
  - a floating mini player.

### 4.6 Security and privacy

- **Keychain** for credentials (requires stable code signing; §14.5).
- **No telemetry.** No third-party servers other than those the user's own services rely on (TMDB/TVDB artwork, plex.tv authentication).
- Logs are redacted (keys and tokens stripped). Support bundles are exported locally, never uploaded.

### 4.7 Localization

String Catalog. **English and French first**, with community translations open (§14).

---

## 5. Hybrid player

### 5.1 Goal

Play **everything**, from MKV 4K HDR/Dolby Vision with TrueHD/DTS and PGS/ASS subtitles to FLAC music, at the **best possible quality** with the **least server work**, without the user ever thinking about engines.

### 5.2 Three paths

| Path | Engine | When | Server load | Quality |
| --- | --- | --- | --- | --- |
| **A. Native direct play** | AVPlayer | MP4/MOV/M4V with supported codecs: H.264, HEVC Main/Main10, HDR10, HLG, Dolby Vision 5/8.1/8.4, AV1 where hardware-decoded; AAC, AC-3, E-AC-3/Atmos, ALAC, FLAC; text subtitles | None | Original |
| **B. Direct stream (remux)** | Media server → HLS, AVPlayer | Video is compatible but the container, audio or subtitles are not. The server remuxes **without re-encoding video** and converts only the audio (e.g. TrueHD/DTS → E-AC-3) | Low | Original video, converted audio |
| **C. Lossless direct play** | libmpv (MPVKit) | Everything else, or when "Maximum quality" is chosen: TrueHD/DTS-HD decoded losslessly, PGS/ASS rendered exactly, Dolby Vision profile 7, exotic codecs | None | Original, lossless |

A full server transcode (video re-encode) is only a **last resort** (bandwidth cap, unplayable format), and is clearly flagged in the UI.

### 5.3 Decision engine

For each playback, Pilothouse reads the media server's media, part and stream data and decides:

1. Container and codecs supported by AVPlayer, and the chosen subtitle is text or none → **A**.
2. Compatible video but an unsupported container, audio or subtitle →
   - **B** when the preference is "Native",
   - **C** when it is "Maximum quality" or the subtitle is image-based (PGS/VobSub).
3. Otherwise → **C**.
4. If C fails → server transcode, with an explanation.

The client profile sent to the media server declares the Mac's real capabilities: HEVC, Dolby Vision, E-AC-3/Atmos, the current display's resolution and HDR support. Plex gets them via `X-Plex-Client-Profile-Extra`, Jellyfin and Emby via a `DeviceProfile`. This keeps the server from transcoding when it doesn't need to.

**Settings:** Automatic (default) · Always native · Always maximum quality, global and per library or per title. A small glass badge in the info overlay shows **Direct · Remux · Lossless · Transcode**.

### 5.4 Audio tracks

| ID | User story | P |
| --- | --- | --- |
| PLAY-A1 | I want to pick the audio track (language, codec, channels, title, commentary) from a glass menu while playing | P0 |
| PLAY-A2 | I want **language preferences**, global and **per show** (e.g. original audio for anime), applied automatically | P0 |
| PLAY-A3 | I want my choice saved on the media server so my other devices use it too | P0 |
| PLAY-A4 | I want **night mode** (dynamic range compression) and **dialogue boost** | P1 |
| PLAY-A5 | I want an **audio delay** (± ms), remembered per title | P1 |
| PLAY-A6 | I want multichannel output (up to 7.1) when my output supports it, and to see what is really being played | P1 |
| PLAY-A7 | I want a clear indication when audio is converted ("TrueHD → E-AC-3") and a one-click switch to the lossless path | P1 |

Note: macOS cannot bitstream TrueHD/DTS-HD to a receiver. Path C decodes them to lossless multichannel PCM. AC-3 and DTS core can pass through S/PDIF (advanced option).

### 5.5 Subtitles

| ID | User story | P |
| --- | --- | --- |
| PLAY-S1 | I want to pick a subtitle (embedded, external, forced, SDH) with language and format shown | P0 |
| PLAY-S2 | I want automatic rules: "forced only when audio is in my language", "always my language when audio is foreign", per show | P0 |
| PLAY-S3 | I want PGS/VobSub and styled ASS rendered faithfully | P0 |
| PLAY-S4 | I want to **search and download subtitles** during playback, via the media server's providers or **Bazarr** when connected | P1 |
| PLAY-S5 | I want to **shift timing** (keyboard G/H, ±50 ms) and save it, or ask Bazarr to **auto-sync** | P1 |
| PLAY-S6 | I want to style subtitles (size, font, colour, background, position, outline) with a live preview over the paused frame | P1 |
| PLAY-S7 | I want **dual subtitles** (two languages at once) for language learning | P2 |
| PLAY-S8 | I want to drop an `.srt`/`.ass` file onto the player to load it | P2 |

### 5.6 Video

| ID | User story | P |
| --- | --- | --- |
| PLAY-V1 | I want HDR10/Dolby Vision shown in EDR on capable displays, and clean tone mapping on SDR displays | P0 |
| PLAY-V2 | I want to choose the **version** when a title has several (4K, 1080p, editions) | P0 |
| PLAY-V3 | I want fit, fill (crop), zoom and automatic black-bar crop | P1 |
| PLAY-V4 | I want a **"Stats for nerds"** glass overlay: path, codecs, bitrate, dropped frames, buffer, HDR state | P1 |
| PLAY-V5 | I want **refresh-rate matching** on external displays (23.976/24/25/50/60 Hz), as an option | P2 |
| PLAY-V6 | I want picture adjustments (brightness, contrast, deband, sharpen) on the lossless path | P2 |

### 5.7 Playback, navigation and comfort

| ID | User story | P |
| --- | --- | --- |
| PLAY-N1 | I want to resume where I left off on any device (timeline reporting, watched at ~90 %) | P0 |
| PLAY-N2 | I want Liquid Glass controls that fade away while playing and return on movement | P0 |
| PLAY-N3 | I want **thumbnail previews** while scrubbing (Plex BIF / Jellyfin trickplay) | P0 |
| PLAY-N4 | I want **skip intro / skip credits** (server markers), as an animated button or automatically | P0 |
| PLAY-N5 | I want **up next** with a countdown, and a "still watching?" check | P0 |
| PLAY-N6 | I want chapters as a visual strip with thumbnails | P1 |
| PLAY-N7 | I want Picture in Picture, AirPlay, native full screen, media keys and Now Playing | P0 |
| PLAY-N8 | I want a floating **mini player** that keeps playing while I browse or manage | P1 |
| PLAY-N9 | I want complete shortcuts: space, ←/→ ±10 s, ⇧ ±60 s, ↑/↓ volume, F full screen, A audio, S subtitles, N next, `,`/`.` frame step, `[`/`]` speed | P0 |
| PLAY-N10 | I want **trackpad gestures**: two-finger horizontal swipe to scrub with a preview, pinch to fill or fit, Force Click on the timeline to add a bookmark | P1 |
| PLAY-N11 | I want playback speed 0.5×–2× with pitch correction | P1 |
| PLAY-N12 | I want playback to survive network hiccups (auto-resume, adjustable buffer) | P1 |
| PLAY-N13 | I want to **download** a movie or season to the Mac for offline viewing (original or optimized) | P2 |
| PLAY-N14 | I want **watch together** sync with another device on the server | P2 |
| PLAY-N15 | I want personal **bookmarks** at timestamps, with a short note | P2 |

---

## 6. Library mode

Library mode works with Plex, Jellyfin or Emby. If none is connected, it uses \*arr libraries in browse-only mode.

### 6.1 Accounts

| ID | User story | P |
| --- | --- | --- |
| LIB-C1 | I want to sign in to Plex with a code (PIN flow), and to Jellyfin/Emby with Quick Connect or a password, never storing passwords | P0 |
| LIB-C2 | I want my servers found automatically, preferring local connections | P0 |
| LIB-C3 | I want to **switch users** (Plex Home, Jellyfin/Emby users), with PIN | P1 |
| LIB-C4 | I want my media-server user linked to my request-service user | P1 |

### 6.2 Home

| ID | User story | P |
| --- | --- | --- |
| LIB-H1 | I want a full-bleed **hero** (artwork extended under the toolbar) cycling featured titles, with an optional muted trailer | P0 |
| LIB-H2 | I want **Continue watching**, **Up next**, **Recently added** per library | P0 |
| LIB-H3 | I want **Coming soon** (from the \*arr calendars) and **Downloading now** (live progress) rows | P0 |
| LIB-H4 | I want to reorder, hide and pin home rows | P1 |
| LIB-H5 | I want smart rows: "Because you watched X", "Short tonight (< 100 min)", "Forgotten gems" | P2 |

### 6.3 Browse

| ID | User story | P |
| --- | --- | --- |
| LIB-B1 | I want poster grid, detailed list and 16:9 grid layouts | P0 |
| LIB-B2 | I want filters (unwatched, genre, year, decade, resolution, HDR, audio codec, language, studio, actor, rating, added since) as glass chips, plus sort | P0 |
| LIB-B3 | I want an A–Z scrubber along the edge and quick jump-to-top | P0 |
| LIB-B4 | I want **collections** and **playlists**: create, edit, reorder by drag and drop | P1 |
| LIB-B5 | I want poster badges: unwatched, progress, 4K/HDR/DV/Atmos, "Upgrade available", "Leaving soon" | P0 |
| LIB-B6 | I want to mark watched or unwatched (title, season, multi-selection) | P0 |
| LIB-B7 | I want to save filtered views as sidebar shortcuts | P1 |

### 6.4 Title page (shared by both modes)

| ID | User story | P |
| --- | --- | --- |
| LIB-D1 | I want an immersive page: extended backdrop, title logo, metadata, ratings, synopsis, **Play / Resume / Trailer** | P0 |
| LIB-D2 | I want to choose version, audio and subtitles **before** playing | P0 |
| LIB-D3 | I want seasons and episodes with thumbnails, progress, hover synopsis and watched toggles | P0 |
| LIB-D4 | I want clickable cast leading to a **person page** (filmography, what I own, what I'm missing) | P1 |
| LIB-D5 | I want extras (trailers, behind the scenes, deleted scenes) and similar titles | P1 |
| LIB-D6 | I want file info (container, codecs, bitrate, HDR, size, path) in an expandable glass panel | P0 |
| LIB-D7 | I want to **fix match**, refresh metadata, choose poster and background, and edit fields and tags | P1 |
| LIB-D8 | I want, in Manage mode, the manager, request, download, subtitle and maintenance tabs on the same page | P0 |
| LIB-D9 | I want to rate titles and add them to my watchlist | P1 |

### 6.5 Universal search

| ID | User story | P |
| --- | --- | --- |
| LIB-R1 | I want a **⌘K command palette** in glass that searches everything: library, \*arr libraries, titles I don't own (request service), people, downloads, indexers, settings and **actions** ("Pause all downloads") | P0 |
| LIB-R2 | I want grouped results with inline actions: Play, Open, Request, Search releases | P0 |
| LIB-R3 | I want recent searches and type-ahead suggestions | P1 |

### 6.6 History and stats

| ID | User story | P |
| --- | --- | --- |
| LIB-S1 | I want my **watch history** with one-click resume | P1 |
| LIB-S2 | I want personal stats: hours watched, genres, completed shows, a yearly "Wrapped" | P2 |
| LIB-S3 | I want to see current server sessions (who watches what, direct or transcode) and stop one | P1 |

---

## 7. Manage mode — full parity per service

**Rule:** every action in a service's web UI must exist in Pilothouse. Parity is tracked with a per-service checklist generated from each API (the Servarr apps publish OpenAPI specs; Maintainerr exposes Swagger).

### 7.1 Indexer managers (Prowlarr, Jackett)

| ID | User story | P |
| --- | --- | --- |
| IDX-1 | I want to **add an indexer** from the definition catalog (search; filter by public, private, language and protocol), with a form generated from the schema | P0 |
| IDX-2 | I want to **edit** an indexer: base URL, credentials, cookies, categories, tags, priority, app profile, proxy, query and grab limits | P0 |
| IDX-3 | I want to **delete** one or several indexers, with confirmation and undo | P0 |
| IDX-4 | I want to **clone** and **test before saving** | P1 |
| IDX-5 | I want to manage **indexer proxies** (FlareSolverr, HTTP, SOCKS): add, test, assign by tag, and diagnose failing ones | P0 |
| IDX-6 | I want to manage **applications** (Radarr, Sonarr, Lidarr…): add, sync level, categories, test, sync now | P0 |
| IDX-7 | I want to manage download clients and **sync profiles** | P1 |
| IDX-8 | I want **charts**: queries, grabs, response times and failures per indexer over time | P1 |
| IDX-9 | I want a bulk editor (enable, disable, priority, tags) | P1 |
| IDX-10 | I want each indexer's status (disabled until, last error) and a one-click re-enable | P0 |
| IDX-11 | I want tags, notifications and general settings (auth, backups, updates) | P2 |
| IDX-12 | I want advanced search: by IMDb/TMDB/TVDB ID, season/episode, exact categories, then download the `.torrent`/`.nzb` or send it to a chosen client | P1 |

### 7.2 Movie, show and music managers (Radarr, Sonarr, Lidarr)

Shared across the three, using each one's own vocabulary:

| ID | User story | P |
| --- | --- | --- |
| ARR-1 | I want **manual import** for blocked or unmatched downloads: pick the item, quality, language and release group, then import | P0 |
| ARR-2 | I want a **bulk editor**: multi-select in grid or table, then monitoring, profile, root folder (with move), tags, search, delete | P0 |
| ARR-3 | I want the **blocklist** (view, remove, clear) | P0 |
| ARR-4 | I want **import lists** (Trakt, IMDb, TMDB, Plex watchlist, MusicBrainz…) and exclusions | P1 |
| ARR-5 | I want to edit **quality profiles**, **custom formats** (scores), release profiles and metadata profiles, with a TRaSH Guides import (STACK-12) | P1 |
| ARR-6 | I want **rename preview**, then rename the selection | P1 |
| ARR-7 | I want root folders, naming, media management, download clients, indexers, notifications, metadata and general settings | P2 |
| ARR-8 | I want backups (create, download, restore) and updates | P2 |
| ARR-9 | I want to replace a file in one action ("delete and search for better") | P1 |
| ARR-10 | I want the release that produced each file, with its indexer and score | P1 |

Product-specific:

| ID | User story | P |
| --- | --- | --- |
| RAD-1 | I want **collections** (TMDB): monitor them and add missing movies | P1 |
| RAD-2 | I want credits, alternate titles and extra files | P1 |
| SON-1 | I want **Season Pass**: monitor seasons across many shows at once | P0 |
| SON-2 | I want episode multi-selection (monitor, search, delete files) | P0 |
| SON-3 | I want scene and absolute numbering (anime) visible and editable | P2 |
| LID-1 | I want artists, albums (release groups and editions) and tracks, with per-album monitoring | P1 |
| LID-2 | I want album covers in a beautiful grid, and a track list with file quality (FLAC/MP3, bitrate) | P1 |

### 7.3 Subtitles (Bazarr)

| ID | User story | P |
| --- | --- | --- |
| BAZ-1 | I want **wanted** subtitles for movies and episodes, with search all / search one | P1 |
| BAZ-2 | I want a **manual search** showing provider results (score, hearing impaired, forced), then download | P1 |
| BAZ-3 | I want to **upload** a subtitle file and **sync** its timing | P1 |
| BAZ-4 | I want history, blacklist, provider status and language profiles | P2 |
| BAZ-5 | I want subtitle status per title on the title page (available languages, missing ones) | P1 |

### 7.4 Requests (Seerr lineage, Ombi)

| ID | User story | P |
| --- | --- | --- |
| REQ-1 | I want to **edit a request** (server, profile, folder, seasons), before or after approval | P0 |
| REQ-2 | I want **person, collection, studio, network and genre** pages | P1 |
| REQ-3 | I want my **watchlist** and to request from it | P1 |
| REQ-4 | I want **user management**: permissions, quotas, auto-approve | P1 |
| REQ-5 | I want **media actions**: mark available, remove from the request service, delete files via the \*arr | P1 |
| REQ-6 | I want to approve or decline from a **macOS notification** | P1 |
| REQ-7 | I want blocklist, service settings and notifications | P2 |
| REQ-8 | I want to filter requests by user, type and status, with bulk actions | P1 |

### 7.5 Download clients (qBittorrent, Transmission, Deluge, rTorrent, SABnzbd, NZBGet)

| ID | User story | P |
| --- | --- | --- |
| DL-1 | I want one unified list (all clients, or one at a time) with the same columns, filters and actions | P0 |
| DL-2 | I want **RSS feeds and auto-download rules** wherever the client supports them | P1 |
| DL-3 | I want the client's **search plugins** (qBittorrent) | P1 |
| DL-4 | I want a **torrent creator** | P2 |
| DL-5 | I want a **piece map** and **per-torrent speed graphs** in the inspector | P1 |
| DL-6 | I want a bulk editor with preview (category/label, tags, path, limits) | P0 |
| DL-7 | I want to **jump from a download to its movie, episode or album** | P0 |
| DL-8 | I want saved filters (e.g. "ratio < 1 and private") | P1 |
| DL-9 | I want alerts: tracker errors, stalled downloads, disk almost full, failed usenet post-processing | P1 |
| DL-10 | I want usenet specifics: post-processing stages, repair/unpack progress, retry, priority, scripts | P0 |
| DL-11 | I want advanced client options (IP filter, proxy, libtorrent tuning…) | P2 |

### 7.6 Maintenance (Maintainerr)

| ID | User story | P |
| --- | --- | --- |
| MNT-1 | I want to connect Maintainerr (discovery on its usual port) | P0 |
| MNT-2 | I want **collections** ("Leaving soon") with each item's deletion date, and to remove items from them | P0 |
| MNT-3 | I want to view, toggle, **create and edit rules** in a visual builder: conditions on media server, \*arr, request service and stats data; operators; schedule | P1 |
| MNT-4 | I want to **exclude** an item from all rules from its title page | P0 |
| MNT-5 | I want to run rules now and read the log | P1 |
| MNT-6 | I want to see how much space each rule will free | P1 |

---

## 8. Everything connected

| ID | User story | P |
| --- | --- | --- |
| LINK-1 | I want a **life timeline** on every title: requested → searched → grabbed (indexer, release) → downloading (live) → imported → subtitles fetched → in the library → watched → leaving soon | P0 |
| LINK-2 | I want posters to show **live download progress**, and every download to show which title it feeds | P0 |
| LINK-3 | I want **missing episodes** shown as ghosts in a show, with request or search in one click | P0 |
| LINK-4 | I want discovery results to say "In your library" and play immediately | P0 |
| LINK-5 | I want an \*arr import to trigger a **targeted library scan** of that folder | P1 |
| LINK-6 | I want to **delete a title everywhere** in one action: media server, \*arr (files and exclusion), download (data), request, subtitles. Every step is previewed and can be unticked | P0 |
| LINK-7 | I want to see, from an indexer, which library items came from it | P2 |
| LINK-8 | I want an in-app **notification center** for events from every service, each linking to its object | P1 |
| LINK-9 | I want drag and drop across areas: a poster onto "Request", a download onto a category, an episode onto a playlist | P1 |

---

## 9. Features no media server has

| ID | Idea | P |
| --- | --- | --- |
| NEW-1 | **Upgrade Radar**: compare each file to its profile and to what's available (HDR, DV, Atmos, remux), with an "Upgrade" button that opens a pre-filtered interactive search | P1 |
| NEW-2 | **Storage insights**: size by library, show, codec and resolution; duplicates; never watched; reclaimable space, with actions | P1 |
| NEW-3 | **Language profiles per show**, applied to playback *and* to \*arr searches (prefer MULTi/dubbed releases) | P1 |
| NEW-4 | **Tonight**: suggestions based on the time I have, mood or genre, from what I haven't watched | P2 |
| NEW-5 | **Stack health**: failing indexers, tracker errors, disks, private-tracker ratios, failed imports, down containers, each with a remedy | P1 |
| NEW-6 | **Autopilot rules**: "if a show I watch gets a 4K DV episode, replace the 1080p", "pause seeding while I stream", "throttle downloads at 20:00" | P2 |
| NEW-7 | **Smart prefetch**: cache the next episode locally before going offline | P2 |
| NEW-8 | **Calendar sync** (EventKit or iCal) for followed releases | P1 |
| NEW-9 | **Living-room mode**: large-type UI driven by keyboard or a Bluetooth remote | P2 |
| NEW-10 | **Release comparator**: two releases side by side before grabbing | P2 |
| NEW-11 | **"Previously on"**: a recap of recently watched episodes before resuming | P2 |
| NEW-12 | **Share cards**: a generated image card of what I'm watching | P2 |

macOS integrations:

| ID | Idea | P |
| --- | --- | --- |
| MAC-1 | **Widgets**: Continue watching, Downloads, Upcoming, Pending requests, Stack health | P1 |
| MAC-2 | **Spotlight**: find and play library titles from Spotlight | P1 |
| MAC-3 | **Shortcuts / App Intents**: "Play the next episode of X", "Request Dune", "Pause downloads for 1 hour" | P1 |
| MAC-4 | **Actionable notifications**: approve, decline, play, open | P1 |
| MAC-5 | **Menu bar**: downloads, requests and now playing with controls | P1 |
| MAC-6 | **Services menu**: "Search in Pilothouse" on selected text or a magnet link | P2 |
| MAC-7 | **Focus filters**: hide request notifications during a Focus | P2 |

---

## 10. Design language and detail

### 10.1 Foundations: Apple design language, everywhere

- **Native first.**
  - System controls: Table, List, Form, Picker, Menu, Toggle, Slider, Stepper, Inspector, NavigationSplitView, Settings, MenuBarExtra.
  - SF Pro and SF Mono; SF Symbols for every icon, with no custom icon fonts.
  - System colours and materials.
  - Liquid Glass for navigation and controls.
- **One coherent system.** All custom components live in `PilothouseUI` and are built from the tokens below. No ad-hoc paddings or colours in feature code: a lint rule enforces this.

### 10.2 Tokens

| Token family | Definition |
| --- | --- |
| **Spacing** | 4-pt grid: 2, 4, 8, 12, 16, 20, 24, 32, 40, 56, 72 |
| **Radii** | Concentric: inner radius = outer radius − padding (`ConcentricRectangle`); 6 (chips), 10 (thumbnails), 14 (posters), 20 (cards), 28 (hero panels) |
| **Glass** | `regular` for controls over UI; `clear` over imagery (player, hero), with a scrim for legibility; `tinted` only for state (selected, alert); grouped in `GlassEffectContainer` so neighbouring shapes merge and morph |
| **Materials** | Fallbacks for Reduce Transparency: `.regularMaterial` and opaque surfaces with equivalent contrast |
| **Colour** | Semantic system colours. One **accent per service** used sparingly: icons and small tints, never large fills. **Artwork-derived palette** per title (dominant and vibrant colours, contrast-checked against WCAG AA) tints the title page's glass and buttons |
| **Typography** | Large Title 34 / Title 28 / Title 2 22 / Headline 17 semibold / Body 15 / Callout 14 / Caption 12 / Caption 2 11. Monospaced digits for speeds, sizes, times and counts. Optical sizes respected. Tracking tightened on large titles |
| **Elevation** | Three levels: flat (content), raised (cards: soft shadow, 1-pt inner highlight), floating (glass: system glass shadow). No custom harsh shadows |
| **Iconography** | SF Symbols with hierarchical or palette rendering; variable colour for progress and signal; `symbolEffect` for state changes (bounce on success, pulse while working, replace for toggles) |
| **Haptics** | Force Touch trackpad feedback (`NSHapticFeedbackManager`) on snap points: slider detents, poster-size steps, drag-to-reorder drops |

### 10.3 Components (each with every state designed)

PosterCard · BackdropHero · TitleLogo · GlassChip · GlassSegmented · StatTile · ProgressRing · LiveProgressBar · TrackPicker · SubtitleStyler · Timeline (life timeline) · EpisodeRibbon · PersonBubble · RatingBadge · QualityBadges (4K, HDR, DV, Atmos) · ServiceBadge · Toast · Banner · EmptyState · ErrorState · Skeleton · CommandPalette · FloatingActionBar (multi-select) · Inspector sections · DiffView (settings and profile changes).

Each component ships with:
- **States:** default, hover, pressed, focused (keyboard ring), selected, disabled, loading (skeleton), error, empty, and redacted (privacy screenshots);
- **Appearances:** light, dark, Reduce Transparency, Increase Contrast, Reduce Motion;
- **Sizes:** compact, regular and large density;
- **Content stress:** 1-character and 200-character titles, missing artwork, RTL, CJK, emoji, huge numbers;
- **SwiftUI previews and snapshot tests** covering all of the above (§13).

### 10.4 Imagery

- **Right-sized images:** request the exact pixel size from the server (Plex photo transcoder, Jellyfin `maxWidth`, TMDB sizes). Never load originals for thumbnails.
- **Placeholders:** the dominant colour or a BlurHash of the artwork until it loads, then a 180 ms cross-fade. Never a grey box popping.
- **Missing artwork** gets a generated poster: the title set in SF Pro on a gradient from a deterministic palette, plus a subtle symbol for the type (film, tv, music.note). It looks designed, not broken.
- **Logos:** use title logos (clearlogo) on heroes when available, otherwise typeset titles.
- **Aspect handling:** posters 2:3, thumbnails 16:9, albums 1:1, people circular. Mismatched art is centred with a blurred fill, never stretched.

### 10.5 Micro-details checklist (applies to every screen)

- Pixel-aligned layout on 1× and 2× displays, with baselines aligned across columns.
- Consistent text truncation:
  - titles truncate at the tail;
  - file names truncate in the **middle**, but never cut distinguishing tokens (S01E03, 2160p): smart truncation keeps them;
  - paths truncate at the head.
- Numbers localized:
  - sizes in decimal units (GB);
  - speeds per second with adaptive precision;
  - durations as "1 h 42 min";
  - relative dates ("in 2 days", "yesterday"), with the exact date on hover.
- Pluralization handled by the String Catalog ("1 episode", "2 episodes").
- **Every interactive element** has hover, pressed and focus states, a tooltip (`.help`) and an accessibility label; frequent actions show their shortcut in the tooltip and menu.
- Hit targets of at least 24 × 24 pt, even for small icons.
- Destructive actions are red, confirmed in context (a popover anchored to the button rather than a modal where possible), and **undoable** when the API allows it.
- Copy writing:
  - sentence case;
  - verbs on buttons ("Request movie", not "OK");
  - errors that say what happened and what to do next;
  - no jargon without explanation (tooltips explain "cutoff", "seed ratio"…).
- Loading states never shift layout: skeletons have the final geometry.
- Scroll positions, selections and inspector state are preserved when navigating back.
- No content is ever hidden under glass toolbars (scroll edge effects, correct safe areas).

### 10.6 Adaptive layout

**Rule: no window size may produce overlaps, mid-word clipping, unreachable controls or disproportionate empty space.**

| Width class | Content width | Adaptations |
| --- | --- | --- |
| Compact | < 760 pt | Sidebar collapses to icons, inspector becomes a sheet, toolbars keep primary actions and move the rest into one overflow menu, 2–3 column grids, tables show essential columns only |
| Regular | 760–1,200 pt | Full sidebar, overlay inspector, adaptive grids |
| Wide | 1,200–1,800 pt | Side-by-side inspector, two-column title pages (info + episodes) |
| Extra wide | > 1,800 pt | Text measure capped and centred, denser grids, panoramic hero |

Techniques:
- `ViewThatFits`, custom `Layout`s and `containerRelativeFrame`;
- **grids sized to fill the row exactly** (no ragged gap on the right);
- toolbar priority groups;
- sheets and popovers sized relative to the window, never larger than it;
- full-screen and Split View tested;
- live-resize performance (no re-layout jank during drag).

### 10.7 Accessibility

- VoiceOver on every control, with labels, values and hints, and a logical focus order.
- Full keyboard operation.
- AA contrast on glass, validated with Increase Contrast.
- Reduce Motion alternatives for every animation (§11.5).
- Captions styling respects the system's caption preferences.
- An Accessibility Inspector audit at every milestone.

---

## 11. Motion system

Motion is **bold, smooth and meaningful**: it tells the user where content came from and where it went. It is always interruptible, never blocks input, and has a calm alternative under Reduce Motion.

### 11.1 Motion tokens

| Token | Curve | Use |
| --- | --- | --- |
| `snappy` | spring, response 0.3, damping 0.85 | Toggles, chips, selection |
| `smooth` | spring, response 0.45, damping 1.0 | Layout changes, inspectors, sheets |
| `bold` | spring, response 0.55, damping 0.78 (slight overshoot) | Hero transitions, poster → page, mode switch |
| `gentle` | ease-out 0.25 s | Fades, cross-fades, image reveals |
| `stagger` | 18 ms per item, capped at 240 ms | Grid and row entrances |

Animations use springs, so they are interruptible and velocity-preserving (a gesture hand-off carries the finger's velocity into the spring).

### 11.2 Signature transitions

| ID | Transition | P |
| --- | --- | --- |
| MOT-1 | **Poster → title page.** The poster lifts, grows and becomes the page's poster while the backdrop expands from behind it to fill the window; the metadata rises in with a stagger. Reversed on back. Uses the navigation zoom transition where available on macOS, otherwise `matchedGeometryEffect` | P0 |
| MOT-2 | **Mode switch.** The sidebar's glass morphs between the Library and Manage navigation sets (`glassEffectID`). The content cross-fades with a slight depth push | P0 |
| MOT-3 | **Play.** The title page's backdrop scales into the player; controls fade in on glass, then fade away | P0 |
| MOT-4 | **Player ↔ mini player.** The video shrinks into a floating glass capsule that docks to a corner and can be flung to another corner (inertia, snap with a haptic) | P1 |
| MOT-5 | **Grab / request "flight".** A small copy of the release or poster flies along a curve to the Downloads or Requests item in the sidebar, which pulses its badge | P1 |
| MOT-6 | **Glass action bar.** When items are selected, a floating glass bar rises from the bottom; buttons morph when the selection changes type | P0 |
| MOT-7 | **Toasts** emerge from the control that triggered them and settle at the bottom; a success morphs the icon (bounce) | P1 |
| MOT-8 | **Skip intro** button slides in on glass; when automatic, it turns into a shrinking countdown ring | P0 |
| MOT-9 | **Sheet presentations** grow from their source button where AppKit allows, otherwise use the standard sheet animation | P2 |

### 11.3 Scroll-driven and ambient motion

- **Hero parallax:** the backdrop moves at 0.5× scroll speed and blurs and darkens as content rises over it; the title condenses into the toolbar (large title → inline).
- **Carousel depth:** items near the edges scale to 0.94 and fade slightly (`scrollTransition`); the centred item gets full size.
- **Grid entrance:** a staggered rise and fade the first time a page appears, not on every scroll.
- **Ambient backdrop:** a very slow Ken Burns drift on hero art (respects Reduce Motion).
- **Live data:** numbers roll (`numericText`), progress bars glide, and the speed graph flows continuously without jumps.

### 11.4 Gestures

| ID | Gesture | P |
| --- | --- | --- |
| GES-1 | Two-finger swipe right to go **back**, with the page following the fingers (interactive) | P0 |
| GES-2 | **Pinch** in grids to change poster size, with snap points and a haptic at each size | P1 |
| GES-3 | Two-finger swipe on the player to scrub, with a thumbnail preview | P1 |
| GES-4 | Force Click on a poster for a **peek** (glass preview card with trailer and quick actions) | P1 |
| GES-5 | **3D tilt on hover:** posters rotate a few degrees towards the cursor, with a specular highlight (subtle; off under Reduce Motion) | P1 |
| GES-6 | Drag and drop everywhere sensible (§8 LINK-9), with spring-loaded targets | P1 |
| GES-7 | Rubber-banding on all custom scroll and drag surfaces | P0 |

### 11.5 Reduce Motion

Every motion has a calm alternative: cross-fades instead of zooms, no parallax or tilt, instant numeric updates, and static heroes. It is tested in the snapshot matrix.

---

## 12. Innovative ways to display content

All of these stay within Apple's design language: native materials, SF typography, glass controls, and familiar interactions.

| ID | Idea | Where | P |
| --- | --- | --- | --- |
| VIZ-1 | **Expanding cards** (App Store "Today" style): a card expands in place into a full story, e.g. "This week in your library" | Home | P1 |
| VIZ-2 | **Episode ribbon**: a season as a horizontal film strip. Each episode is a thumbnail with a state underline (aired, downloaded, watched, missing, downloading with live fill). Scrub across seasons; click to play or manage | Title page | P0 |
| VIZ-3 | **Semantic zoom**: pinch out of a library grid to group posters into decades, genres or collections as stacked "piles"; pinch in to open a group | Library | P2 |
| VIZ-4 | **Release-year timeline**: a horizontal timeline of the library by year, with posters stacked per year and density as height | Library | P2 |
| VIZ-5 | **Week strip calendar**: seven glass columns with poster cards per day, today highlighted; a month heat-map above for density | Calendar | P1 |
| VIZ-6 | **Request board**: kanban columns Pending → Approved → Downloading → Available, with drag to approve and live progress on cards | Requests | P1 |
| VIZ-7 | **Download "departures board"**: cards with a live ETA countdown, speed sparkline and phase (downloading, verifying, post-processing, importing) | Activity | P1 |
| VIZ-8 | **Piece map** as a thin glass bar with a shimmering fill where pieces arrive | Torrent inspector | P1 |
| VIZ-9 | **Swarm map**: a world map with peer dots by country, sized by speed | Torrent inspector | P2 |
| VIZ-10 | **Storage sunburst / treemap** (Swift Charts): library → show → season sized by bytes; click to drill down; colour by codec or "last watched" | Insights | P1 |
| VIZ-11 | **Quality matrix**: resolution × codec (or HDR × audio) grid with counts; click a cell to filter the library | Insights | P1 |
| VIZ-12 | **Indexer health panel**: status lights, response-time sparklines and a 24-hour failure heat strip per indexer | Indexers | P1 |
| VIZ-13 | **Filmography timeline** on person pages: credits along a horizontal timeline, owned titles highlighted | Person | P2 |
| VIZ-14 | **Now-playing capsule** in the sidebar footer that morphs into the mini player | Global | P1 |
| VIZ-15 | **Glance cards on hover**: after a short dwell, a glass card with synopsis, ratings, file quality and actions; no navigation needed | Grids | P1 |
| VIZ-16 | **Ambient idle mode**: after inactivity, a slow artwork showcase with "what's new" and "up next" | Library | P2 |
| VIZ-17 | **Progress rings** on show posters (episodes watched or downloaded), animated on change | Library / Manage | P0 |
| VIZ-18 | **Diff views** for settings, profiles and rule changes before saving (green and red, side by side) | Manage | P1 |
| VIZ-19 | **Life timeline** (§8 LINK-1) drawn as a vertical glass rail with icons per service and timestamps | Title page | P0 |

---

## 13. Quality: tests and the UI refinement loop

### 13.1 Fixture server

- A **local mock server** replays recorded API responses for every supported product and version, **anonymized**: public titles and artwork, no IPs, names or keys.
- A **fixture recorder** tool lets contributors capture and anonymize responses from their own servers, to add new products or versions.
- **Data sets:** empty, small, **huge** (10,000 movies, 500 shows, 5,000 albums), long titles, RTL and CJK, errors (401, 404, timeouts, malformed JSON), slow network (throttled).
- Benefits: fast, deterministic tests in CI, and **privacy-safe screenshots** for docs and releases.

### 13.2 Automated tests

| Level | Tool | Scope |
| --- | --- | --- |
| Unit | Swift Testing | Decoding, player decision engine, MediaGraph joins, language rules, formatting, smart truncation |
| Provider contract | Swift Testing + fixtures | Every provider against every recorded version |
| Live integration | Swift Testing (existing 25 tests, extended) | Real servers, reversible writes; opt-in |
| Container integration (CI) | GitHub Actions + Docker service containers | Radarr, Sonarr, Lidarr, Prowlarr, Bazarr, qBittorrent, Transmission, Deluge, SABnzbd, Jellyfin started fresh, then the API clients run against them (§14.4) |
| UI flows | XCUITest | Onboarding, discovery, play, change tracks, request, grab, manual import, add indexer, bulk edit, delete everywhere |
| **Snapshots** | swift-snapshot-testing | Every screen × **6 window sizes** (900×600, 1280×800, 1512×982, 1920×1080, 2560×1440, full screen) × light/dark × Reduce Transparency × Increase Contrast × states (empty, loading, error, filled, huge) × EN/FR |
| Motion | Recorded frame sequences | Key transitions (MOT-1…MOT-8) captured at 60 fps and reviewed; no frame may show overlap or a layout jump |
| Performance | XCTest metrics + signposts | Scroll hitches, launch, playback start, memory |
| Player | Media matrix | MP4 HEVC HDR10, MKV DV p5/p7/p8, TrueHD Atmos, DTS-HD MA, PGS, ASS, multi-audio, VFR, 23.976, FLAC/ALAC music |
| Accessibility | XCUITest + audit | VoiceOver labels, focus order, contrast |

### 13.3 The refinement loop (every milestone, every screen)

1. Generate the full snapshot matrix automatically.
2. **Visual review** of every image against the §10.5 micro-details checklist: alignment, truncation, overflow, contrast, rhythm, density, artwork quality.
3. **Live review** in the running app: continuous live-resize, full screen, Split View, two displays (Retina and non-Retina), trackpad and mouse, keyboard-only pass, VoiceOver pass.
4. **Motion review:** record transitions and check them frame by frame.
5. Fix, regenerate, repeat until there are zero blocking defects.
6. Reference snapshots are versioned, so any visual regression fails CI.

### 13.4 Definition of done (per screen)

- No overlap or bad clipping anywhere in the size matrix.
- Empty, loading, error and huge states designed and beautiful.
- Fully keyboard-operable, correct VoiceOver output.
- Motion smooth (no dropped frames on an M1), with a Reduce Motion alternative.
- Every action reachable from a visible control, a context menu and the menu bar.
- Passes the micro-details checklist (§10.5).

### 13.5 Performance targets

| Target | Budget |
| --- | --- |
| Cold launch to content (from cache) | < 600 ms |
| Library grid with 10,000 items | 120 Hz on ProMotion, no hitches |
| Poster → title page transition | 60/120 fps, first frame < 16 ms |
| Playback start | < 1 s direct, < 2 s remux |
| Memory while browsing | < 400 MB |
| Idle CPU | ~0 % (no off-screen animations; timers paused when hidden) |
| Network | No polling where push exists; conditional requests; de-duplication |

---

## 14. Open source

### 14.1 Principles

- **MIT licensed.** The app and `PilothouseKit` can be reused by other projects (e.g. an iOS client).
- **For every stack.** Product choices go through capabilities, never hard-coded to one setup.
- **Privacy by default.** No telemetry and no accounts; everything stays on the user's Mac and servers.
- **Transparent.** A public roadmap (this file plus GitHub Projects), public decisions (ADRs in `docs/adr/`) and a changelog.

### 14.2 Repository and community

| Item | Content |
| --- | --- |
| `README.md` | Pitch, privacy-safe screenshots, features, install, supported services table |
| `CONTRIBUTING.md` | Setup, architecture tour, coding style, how to add a provider, how to record fixtures, snapshot workflow |
| `CODE_OF_CONDUCT.md` | Contributor Covenant |
| `SECURITY.md` | How to report vulnerabilities privately |
| `docs/` | User guide (per-service setup, reverse proxies, auth types, troubleshooting), ADRs, design system docs with component gallery |
| Issue templates | Bug (with redacted support-bundle export), feature request (linked to a roadmap ID), new service request |
| PR template | Checklist: tests, snapshots, accessibility, Reduce Motion, localization |
| Labels | `family:*`, `provider:*`, `area:ui`, `area:player`, `good first issue`, `help wanted` |
| Discussions | Q&A, show-and-tell, ideas |
| Translations | String Catalog, with community translation via PRs (or a hosted tool such as Weblate) |

### 14.3 Adding a provider (contribution path)

1. Implement the family protocol(s) in `PilothouseKit/Providers/<Product>`.
2. Declare capabilities and supported version ranges.
3. Add discovery fingerprints (ports, endpoints, Bonjour types).
4. Record and anonymize fixtures with the fixture recorder.
5. Add contract tests and a Docker service to CI if an image exists.
6. The UI picks it up automatically through capabilities; there is no UI code to write for standard features.

### 14.4 Compatibility and CI

- **Compatibility matrix** (`docs/compatibility.md`): each product × the versions tested (minimum supported, latest), auth modes, known limitations.
- **GitHub Actions:**
  - macOS: build, unit and snapshot tests;
  - Linux: `PilothouseKit` contract tests plus **live tests against Docker containers** (linuxserver.io images) of Radarr, Sonarr, Lidarr, Prowlarr, Bazarr, qBittorrent, Transmission, Deluge, SABnzbd and Jellyfin, seeded with test data;
  - nightly: the same against each product's latest image, to catch API changes early.
- **Releases:** semantic versioning and generated changelogs (conventional commits), with notes that include privacy-safe screenshots.

### 14.5 Distribution

| Channel | Requirement | P |
| --- | --- | --- |
| GitHub Releases (signed and **notarized**) | Apple Developer ID (removes the `xattr` step and enables the Keychain) | P0 |
| **Sparkle** auto-updates (EdDSA-signed appcast) | Developer ID | P1 |
| **Homebrew cask** (`brew install --cask pilothouse`) | Notarized build | P1 |
| Build from source | Xcode + XcodeGen (documented) | P0 |
| Mac App Store | Sandboxing review; possible later | P2 |

### 14.6 Configuration portability

- **Import** connections from nzb360 backups (done), LunaSea and Ruddarr exports where the format is readable, and plain JSON.
- **Export / import** Pilothouse settings, with secrets excluded or encrypted.
- Configuration profiles (e.g. "Home" and "Travel" sets of URLs).

---

## 15. Milestones

Each milestone ends with the §13.3 refinement loop and a GitHub release.

| # | Milestone | Main content | Exit criteria |
| --- | --- | --- | --- |
| **M0** | Foundations | Package split (Kit / UI / App), family protocols and capabilities, MediaGraph, GRDB store, Router and deep links, design tokens and core components, motion tokens, fixture server and recorder, snapshot matrix in CI, Linux + Docker CI, String Catalog (EN/FR), two-mode skeleton, open-source docs (CONTRIBUTING, CoC, SECURITY, templates) | Snapshot matrix green; app localized; launch from cache; contributors can add a provider by following the docs |
| **M1** | Media server library | Plex + Jellyfin (Emby P1): sign-in, discovery, home rows, libraries, filters, title pages, search, watched state, badges, MOT-1, VIZ-2, VIZ-15, VIZ-17 | 10,000-title library scrolls at 120 Hz; pages pass the size matrix |
| **M2** | Player v1 (native) | Paths A and B, decision engine, audio and text subtitles, language rules, resume and scrobble, trickplay, skip intro/credits, up next, PiP, Now Playing, shortcuts, MOT-3, MOT-8 | The full media matrix plays via A or B; progress syncs on Plex and Jellyfin |
| **M3** | Universal downloads and indexers | Unified download-client family (qBittorrent, Transmission, Deluge, SABnzbd, NZBGet; rTorrent P1), full Prowlarr parity (§7.1) + Jackett, RSS, search plugins, piece map, bulk editor, VIZ-7, VIZ-8, VIZ-12 | Every action of each web UI has an equivalent; CI containers green |
| **M4** | Player v2 (hybrid, lossless) | Path C (mpv), PGS/ASS, TrueHD/DTS lossless, HDR/EDR, stats overlay, subtitle styling and offset, Bazarr search and sync from the player, gestures, mini player (MOT-4) | Lossless verified on DV p7, TrueHD Atmos, PGS; HDR correct on XDR and SDR displays |
| **M5** | Full \*arr parity | Radarr, Sonarr, **Lidarr** (§7.2), **Bazarr** (§7.3), Seerr parity (§7.4), manual import, bulk editors, profiles and custom formats (+ TRaSH import), rename preview, VIZ-6, VIZ-18 | Parity checklists complete per product |
| **M6** | Connected stack | Maintainerr (§7.6), life timeline (LINK-1, VIZ-19), live progress on posters, ghost episodes, delete everywhere, targeted scans, notification center, drag and drop, MOT-5, MOT-6 | A title can be followed from request to deletion without leaving its page |
| **M7** | Music and insights | Music library and gapless player (STACK-9), Upgrade Radar, storage insights (VIZ-10, VIZ-11), language profiles, ⌘K palette complete, stats (Tautulli/Jellystat) | — |
| **M8** | macOS integration | Widgets, Spotlight, App Intents, actionable notifications, menu-bar refresh, calendar sync, Focus filters | — |
| **M9** | Polish and 2.0 release | Accessibility audit, performance targets (§13.5), onboarding (stack detection), notarization + Sparkle + Homebrew, docs site, privacy-safe screenshots and a demo video | Zero blocking defects; all targets met |

**Ordering note:** M3 comes before M4 so the missing Prowlarr features (add, edit, delete indexers) and other download clients land early. M3 and M5 can move ahead of M1 if management matters more than playback.

---

## 16. Decisions to make

| Topic | Options | Recommendation |
| --- | --- | --- |
| Lossless engine | **libmpv via MPVKit** · VLCKit · KSPlayer | **MPVKit**: best rendering (libplacebo / gpu-next), exact PGS/ASS, HDR. LGPL is compatible with MIT when dynamically linked. Prototype first (EDR, 4K DV performance, AppKit embedding) |
| mpv rendering | gpu-next on Vulkan via MoltenVK · OpenGL (deprecated) | gpu-next + MoltenVK if the EDR prototype succeeds |
| Local store | SwiftData · **GRDB (SQLite)** | **GRDB**: predictable performance at 10,000+ items, Linux-friendly for `PilothouseKit` |
| \*arr real time | Custom SignalR client · polling | Custom lightweight SignalR (WebSocket + JSON protocol), with polling fallback |
| Navigation zoom transition on macOS | Native API if available on macOS 26 · `matchedGeometryEffect` | Prototype both in M0; keep whichever is smoother at 120 Hz |
| Distribution | Unsigned (today) · **Developer ID + notarization + Sparkle + Homebrew** | Developer ID (project account) — required for a credible public release and the Keychain |
| Media server priority | Plex first · **Plex and Jellyfin together** | Both in M1 behind the `MediaServer` family (Jellyfin's open API also helps contributors); Emby follows |
| Readarr | Support · skip | Tier 2 for existing installs only (retired upstream); prefer Audiobookshelf/Kavita in Tier 3 |
| Minimum macOS | macOS 26 (today) | Keep macOS 26: Liquid Glass is central to the design |

---

## 17. Risks

| Risk | Mitigation |
| --- | --- |
| Unofficial or changing APIs (Plex, download clients) | Isolated providers, version detection, nightly CI against the latest images, the fixture library |
| mpv HDR/Dolby Vision on macOS less mature than AVPlayer | Early prototype; prefer path B for DV when it's better; document the trade-offs |
| LGPL obligations (libmpv) | Dynamic linking, license notices, documented binary sources |
| Scope (full parity × many products) | Capability-driven UI (standard features need no product-specific UI), parity checklists generated from OpenAPI, community providers |
| Visual quality eroding as screens are added | Snapshot matrix in CI, mandatory refinement loop, design-system lint |
| Motion hurting performance | Motion budgets, Instruments on every signature transition, Reduce Motion paths |
| Personal data in public screenshots | Screenshots generated only from the anonymized fixture server |
| No notarization without a Developer ID | Get a project Developer ID before 2.0; until then, document `xattr` |
| Contributor onboarding friction | Fixture server, one-command setup, provider template, good-first-issues per family |
