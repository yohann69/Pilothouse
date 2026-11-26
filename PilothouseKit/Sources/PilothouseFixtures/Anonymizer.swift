import Foundation
import PilothouseKit

/// Turns raw recordings of a whole stack into a shareable dataset.
///
/// - Every movie / series is replaced by an entry of `SyntheticCatalog` (ids stay consistent across
///   Radarr, Sonarr, Seerr, qBittorrent and Prowlarr).
/// - Users, emails, avatars, API keys, tokens, passwords, IPs, hostnames, paths' user parts, torrent names,
///   info hashes, tracker URLs and indexer names are replaced by synthetic values.
/// - Free-form text that cannot be rewritten structurally (logs, search queries, comments) is regenerated.
/// - Dates move so that the recording instant lands on `anchor`.
/// - JSON shapes and types are preserved so the real clients decode the result.
public final class Anonymizer {
    public struct Options: Sendable {
        public var seed: UInt64
        public var anchor: Date
        public var recordedAt: Date
        /// Strings that must never survive (API keys, server addresses…), checked after anonymizing.
        public var secrets: [String]

        public init(seed: UInt64 = 2026, anchor: Date = Anonymizer.defaultAnchor, recordedAt: Date = Date(), secrets: [String] = []) {
            self.seed = seed; self.anchor = anchor; self.recordedAt = recordedAt; self.secrets = secrets
        }
    }

    public static let defaultAnchor = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
    public static let anchorString = "2026-01-01T00:00:00Z"

    public let options: Options
    public let scrubber: Scrubber
    let shifter: DateShifter

    // Media mapping
    private(set) var movieByTmdb: [Int: CatalogMovie] = [:]
    private(set) var movieByRadarrId: [Int: CatalogMovie] = [:]
    private(set) var seriesByTvdb: [Int: CatalogSeries] = [:]
    private(set) var seriesByTmdb: [Int: CatalogSeries] = [:]
    private(set) var seriesBySonarrId: [Int: CatalogSeries] = [:]
    private var imdbMap: [String: String] = [:]
    private var usedMovies = Set<Int>()
    private var usedSeries = Set<Int>()
    private var libraryTitles: [(String, Either)] = []
    enum Either { case movie(CatalogMovie), series(CatalogSeries) }

    // Other mappings
    private var users: [Int: Int] = [:]
    private var userNames: [String: Int] = [:]
    private var indexerNames: [Int: String] = [:]
    private var trackerHosts: [String: String] = [:]
    private var categories: [String: String] = [:]
    private var releaseNames: [String: String] = [:]
    private var torrentNames: [String: (name: String, entry: Either)] = [:]
    private var robin = 0
    private var guid = 0
    /// Strings that must not appear in the output (checked by `leaks`).
    private var needles = Set<String>()
    /// Torrent / release names, indexer names and tracker hosts of the recording (for the hashed denylist).
    private var denyNames = Set<String>()

    /// Names whose SHA-256 goes into `privacy-denylist.sha256`: release and torrent names, indexer names and
    /// tracker hosts. Never user names, addresses or keys (short values like those could be brute-forced
    /// from a hash; generic rules catch them instead).
    public var denylistNames: [String] {
        denyNames.filter { $0.count >= 4 && !Self.catalogTitles.contains($0) && !Self.publicWords.contains($0) }.sorted()
    }

    public private(set) var warnings: [String] = []

    static let catalogTitles = Set(SyntheticCatalog.movies.map { $0.title.lowercased() } + SyntheticCatalog.series.map { $0.title.lowercased() })
    /// Product and protocol names that are never personal, even when a user name or label contains them.
    static let publicWords: Set<String> = ["plex", "jellyfin", "emby", "torznab", "newznab", "radarr", "sonarr", "prowlarr", "lidarr",
                                           "readarr", "bazarr", "seerr", "overseerr", "jellyseerr", "qbittorrent", "transmission",
                                           "deluge", "sabnzbd", "nzbget", "admin", "user", "local", "owner", "default", "movies", "series"]
    static let people = ["Alex", "Sam", "Jordan", "Taylor", "Morgan", "Casey", "Riley", "Jamie", "Robin", "Drew", "Avery", "Quinn"]
    static let safeLabels: Set<String> = ["4k", "uhd", "hd", "kids", "anime", "documentary", "favorites", "seerr", "radarr", "sonarr",
                                          "movies", "tv", "series", "music", "books", "cross-seed", "cross-seed-link", "upgrade", "french", "english"]

    public init(options: Options = Options()) {
        self.options = options
        scrubber = Scrubber(seed: options.seed)
        shifter = DateShifter(days: DateShifter.days(from: options.recordedAt, to: options.anchor))
        for s in options.secrets where s.count >= 6 { needles.insert(s.lowercased()) }
    }

    // MARK: - Entry point

    public typealias Routes = [(Route, Data)]

    /// Anonymizes every service of a dataset together. `catalogDetails` are Seerr `movie/<id>` / `tv/<id>`
    /// responses for the catalog titles (see `Recorder.recordCatalogDetails`).
    public func run(_ raw: [FixtureKind: Routes], catalogDetails: Routes = []) -> [FixtureKind: Routes] {
        collect(raw)
        var out: [FixtureKind: Routes] = [:]
        // Arr first: they give release names their authoritative media context.
        for kind in [FixtureKind.radarr, .sonarr, .prowlarr, .qbittorrent, .seerr] {
            guard let routes = raw[kind] else { continue }
            out[kind] = transformService(kind, routes)
        }
        if out[.seerr] != nil { out[.seerr]! = buildSeerrCatalog(out[.seerr]!, details: catalogDetails) }
        if out[.prowlarr] != nil { out[.prowlarr]!.append(contentsOf: prowlarrSearch(out[.prowlarr]!)) }
        for k in out.keys { out[k] = out[k]!.map { ($0.0, finalPass($0.1, $0.0)) } }
        return out
    }

    // MARK: - Collection

    private func json(_ routes: Routes, _ path: String) -> [JSONValue] {
        routes.filter { $0.0.path == path }.compactMap { FixtureJSON.decode($0.1) }
    }

    private func collect(_ raw: [FixtureKind: Routes]) {
        let radarr = raw[.radarr] ?? [], sonarr = raw[.sonarr] ?? [], seerr = raw[.seerr] ?? []

        // Library movies, most recent first so recent titles get recent catalog entries.
        let movies = json(radarr, "/api/v3/movie").flatMap { $0.arrayValue ?? [] }
            .sorted { ($0["year"]?.intValue ?? 0) > ($1["year"]?.intValue ?? 0) }
        for m in movies {
            guard let tmdb = m["tmdbId"]?.intValue else { continue }
            let c = assignMovie(tmdb: tmdb, year: m["year"]?.intValue, original: m)
            if let id = m["id"]?.intValue { movieByRadarrId[id] = c }
        }
        let series = json(sonarr, "/api/v3/series").flatMap { $0.arrayValue ?? [] }
            .sorted { ($0["year"]?.intValue ?? 0) > ($1["year"]?.intValue ?? 0) }
        for s in series {
            let c = assignSeries(tvdb: s["tvdbId"]?.intValue, tmdb: s["tmdbId"]?.intValue, year: s["year"]?.intValue, original: s)
            if let id = s["id"]?.intValue { seriesBySonarrId[id] = c }
        }
        // Seerr: users and request-only media.
        for r in seerr where r.0.path.hasPrefix("/api/v1/") {
            guard let v = FixtureJSON.decode(r.1) else { continue }
            visitObjects(v) { o in
                if o["permissions"] != nil, o["id"]?.intValue != nil, o["userType"] != nil || o["displayName"] != nil {
                    self.user(o)
                }
                if let type = o["mediaType"]?.stringValue, let tmdb = o["tmdbId"]?.intValue, o["status"] != nil {
                    if type == "movie" { _ = self.assignMovie(tmdb: tmdb, year: nil, original: nil) }
                    else if type == "tv" { _ = self.assignSeries(tvdb: o["tvdbId"]?.intValue, tmdb: tmdb, year: nil, original: nil) }
                }
            }
            // Titles of request-only media (from their recorded detail pages) must be scrubbed too.
            if let id = Int(r.0.path.split(separator: "/").last ?? ""), r.0.path.hasPrefix("/api/v1/movie/"), let c = movieByTmdb[id] {
                for k in ["title", "originalTitle"] { if let t = v[k]?.stringValue { registerTitle(t, c.title, year: nil, newYear: c.year) } }
            }
            if let id = Int(r.0.path.split(separator: "/").last ?? ""), r.0.path.hasPrefix("/api/v1/tv/"), let c = seriesByTmdb[id] {
                for k in ["name", "originalName"] { if let t = v[k]?.stringValue { registerTitle(t, c.title, year: nil, newYear: nil) } }
            }
        }
        // Prowlarr indexers.
        for v in json(raw[.prowlarr] ?? [], "/api/v1/indexer") {
            for (i, ix) in (v.arrayValue ?? []).enumerated() {
                guard let id = ix["id"]?.intValue else { continue }
                let name = "Tracker " + String(UnicodeScalar(UInt8(65 + i % 26)))
                indexerNames[id] = name
                for k in ["name", "definitionName", "sortName"] {
                    if let n = ix[k]?.stringValue, n.count >= 3 { scrubber.add(n, name, minLength: 3); needles.insert(n.lowercased()); denyNames.insert(n.lowercased()) }
                }
                for u in ix["indexerUrls"]?.arrayValue ?? [] {
                    if let h = u.stringValue.flatMap({ URLComponents(string: $0)?.host }) { trackerHost(h) }
                }
            }
        }
        // qBittorrent trackers.
        for v in json(raw[.qbittorrent] ?? [], "/api/v2/sync/maindata") {
            for (url, _) in v["trackers"]?.objectValue ?? [:] {
                if let h = URLComponents(string: url)?.host { trackerHost(h) }
            }
        }
    }

    private func visitObjects(_ v: JSONValue, _ f: ([String: JSONValue]) -> Void) {
        switch v {
        case .object(let o): f(o); o.values.forEach { visitObjects($0, f) }
        case .array(let a): a.forEach { visitObjects($0, f) }
        default: break
        }
    }

    // MARK: - Assignment

    @discardableResult
    func assignMovie(tmdb: Int, year: Int?, original: JSONValue?) -> CatalogMovie {
        if let m = movieByTmdb[tmdb] { return m }
        let pool = SyntheticCatalog.movies.filter { !usedMovies.contains($0.tmdbId) }
        let c: CatalogMovie
        if pool.isEmpty {
            c = SyntheticCatalog.movies[abs(tmdb) % SyntheticCatalog.movies.count]
            warnings.append("Catalog exhausted: movie \(tmdb) reuses \(c.title)")
        } else if let y = year, y > 0 {
            c = pool.min { abs($0.year - y) < abs($1.year - y) }!
        } else {
            c = pool[robinIndex(pool.count)]
        }
        usedMovies.insert(c.tmdbId)
        movieByTmdb[tmdb] = c
        if let original {
            if let i = original["imdbId"]?.stringValue, !i.isEmpty { imdbMap[i] = c.imdbId }
            let y = original["year"]?.intValue
            for k in ["title", "originalTitle"] {
                if let t = original[k]?.stringValue { registerTitle(t, c.title, year: y, newYear: c.year) }
            }
            for alt in original["alternateTitles"]?.arrayValue ?? [] {
                if let t = alt["title"]?.stringValue, t.count >= 8 { scrubber.add(t, c.title) }
            }
            if let p = original["path"]?.stringValue, let last = p.split(separator: "/").last {
                scrubber.add(String(last), "\(ReleaseNames.folder(c.title)) (\(c.year))")
            }
            libraryTitles.append((Scrubber.plain(original["title"]?.stringValue ?? "").lowercased(), .movie(c)))
        }
        return c
    }

    @discardableResult
    func assignSeries(tvdb: Int?, tmdb: Int?, year: Int?, original: JSONValue?) -> CatalogSeries {
        if let tvdb, let s = seriesByTvdb[tvdb] { if let tmdb { seriesByTmdb[tmdb] = s }; return s }
        if let tmdb, let s = seriesByTmdb[tmdb] { if let tvdb { seriesByTvdb[tvdb] = s }; return s }
        let pool = SyntheticCatalog.series.filter { !usedSeries.contains($0.tmdbId) }
        let c: CatalogSeries
        if pool.isEmpty {
            c = SyntheticCatalog.series[abs(tvdb ?? tmdb ?? 0) % SyntheticCatalog.series.count]
            warnings.append("Catalog exhausted: series \(tvdb ?? tmdb ?? 0) reuses \(c.title)")
        } else if let y = year, y > 0 {
            c = pool.min { abs($0.year - y) < abs($1.year - y) }!
        } else {
            c = pool[robinIndex(pool.count)]
        }
        usedSeries.insert(c.tmdbId)
        if let tvdb, tvdb > 0 { seriesByTvdb[tvdb] = c }
        if let tmdb, tmdb > 0 { seriesByTmdb[tmdb] = c }
        if let original {
            if let i = original["imdbId"]?.stringValue, !i.isEmpty { imdbMap[i] = c.imdbId }
            if let t = original["title"]?.stringValue { registerTitle(t, c.title, year: nil, newYear: nil) }
            for alt in original["alternateTitles"]?.arrayValue ?? [] {
                if let t = alt["title"]?.stringValue, t.count >= 8 { scrubber.add(t, c.title) }
            }
            if let p = original["path"]?.stringValue, let last = p.split(separator: "/").last {
                scrubber.add(String(last), ReleaseNames.folder(c.title))
            }
            libraryTitles.append((Scrubber.plain(original["title"]?.stringValue ?? "").lowercased(), .series(c)))
        }
        return c
    }

    private func registerTitle(_ t: String, _ new: String, year: Int?, newYear: Int?) {
        let catalogTitles = Self.catalogTitles
        if let year, let newYear {
            scrubber.add("\(t) (\(year))", "\(new) (\(newYear))")
            scrubber.add("\(t) \(year)", "\(new) \(newYear)")
        }
        scrubber.add(t, new)
        // Single-word titles ("Obsession") are ordinary words that public TMDB text legitimately contains.
        if t.count >= 5, t.contains(" "), !catalogTitles.contains(t.lowercased()) { needles.insert(t.lowercased()) }
    }

    private func robinIndex(_ n: Int) -> Int {
        robin += 1
        return Int((UInt64(robin) &* 2_654_435_761 &+ options.seed) % UInt64(max(n, 1)))
    }

    private func user(_ o: [String: JSONValue]) {
        guard let id = o["id"]?.intValue, users[id] == nil else { return }
        let n = users.count
        users[id] = n
        let name = Self.people[n % Self.people.count] + (n >= Self.people.count ? "\(n / Self.people.count + 1)" : "")
        for k in ["email", "plexUsername", "jellyfinUsername", "username", "displayName"] {
            guard let v = o[k]?.stringValue, !v.isEmpty else { continue }
            needles.insert(v.lowercased())
            scrubber.add(v, name, minLength: 3)
            userNames[v.lowercased()] = n
            // "Name123" → "Name": stems show up in tags, folders and log lines.
            let stem = String(v.prefix { $0.isLetter })
            if stem.count >= 4, !Self.publicWords.contains(stem.lowercased()) { scrubber.add(stem, name); needles.insert(stem.lowercased()) }
            if let local = v.split(separator: "@").first, v.contains("@"), local.count >= 4 {
                scrubber.add(String(local), name.lowercased()); needles.insert(local.lowercased())
            }
        }
        if let avatar = o["avatar"]?.stringValue, let h = URLComponents(string: avatar)?.path, h.count > 8 { needles.insert(h.lowercased()) }
    }

    private func userName(_ id: Int?) -> String {
        guard let id, let n = users[id] else { return "Alex" }
        return Self.people[n % Self.people.count] + (n >= Self.people.count ? "\(n / Self.people.count + 1)" : "")
    }

    @discardableResult
    private func trackerHost(_ h: String) -> String {
        let k = h.lowercased()
        if let t = trackerHosts[k] { return t }
        let letter = String(UnicodeScalar(UInt8(97 + trackerHosts.count % 26)))
        let new = "tracker-\(letter).example.invalid"
        trackerHosts[k] = new
        scrubber.setHost(k, new)
        needles.insert(k); denyNames.insert(k)
        // Bare domain labels ("c411") also appear in paths and names.
        if let label = k.split(separator: ".").dropLast().last, label.count >= 4 { scrubber.add(String(label), "tracker-\(letter)") }
        return new
    }

    private func trackerURL(_ url: String) -> String {
        if url.isEmpty || url.hasPrefix("**") { return url }
        guard let h = URLComponents(string: url)?.host else { return "https://tracker.example.invalid/announce" }
        return "https://\(trackerHost(h))/announce"
    }

    private func category(_ c: String) -> String {
        if c.isEmpty || Self.safeLabels.contains(c.lowercased()) { return c }
        if let m = categories[c] { return m }
        let m = "category-\(categories.count + 1)"
        categories[c] = m
        needles.insert(c.lowercased())
        return m
    }

    private func label(_ l: String, id: Int?) -> String {
        if Self.safeLabels.contains(l.lowercased()) { return l }
        return "tag-\(id ?? (categories.count + 1))"
    }

    // MARK: - Release names

    private func entry(for ctx: Ctx) -> Either? {
        if let m = ctx.movie { return .movie(m) }
        if let s = ctx.series { return .series(s) }
        return nil
    }

    /// Stable synthetic release name for an original release / torrent name.
    func releaseName(_ original: String, ctx: Ctx, episode: String? = nil) -> String {
        if original.isEmpty { return original }
        if let r = releaseNames[original] { return r }
        let e = entry(for: ctx) ?? matchLibrary(original)
        let r: String
        switch e {
        case .movie(let m): r = ReleaseNames.make(title: m.title, year: m.year, original: original, group: releaseNames.count, episode: episode)
        case .series(let s): r = ReleaseNames.make(title: s.title, year: nil, original: original, group: releaseNames.count, episode: episode)
        }
        releaseNames[original] = r
        if let ext = ReleaseNames.fileExtension(original) {
            let stem = String(original.dropLast(ext.count + 1))
            if releaseNames[stem] == nil { releaseNames[stem] = r }
        }
        scrubber.add(original, r, minLength: 8)
        if original.count >= 8 { needles.insert(original.lowercased()); denyNames.insert(original.lowercased()) }
        return r
    }

    private func matchLibrary(_ name: String) -> Either {
        let n = Scrubber.plain(name).lowercased()
        var best: (Int, Either)?
        for (t, e) in libraryTitles where !t.isEmpty && (n == t || n.hasPrefix(t + " ")) {
            if best == nil || t.count > best!.0 { best = (t.count, e) }
        }
        if let best { return best.1 }
        if ReleaseNames.episodeTag(name) != nil {
            return .series(SyntheticCatalog.series[robinIndex(SyntheticCatalog.series.count)])
        }
        return .movie(SyntheticCatalog.movies[robinIndex(SyntheticCatalog.movies.count)])
    }

    // MARK: - Transform

    struct Ctx {
        var kind: FixtureKind
        var path: String
        var movie: CatalogMovie?
        var series: CatalogSeries?
        var mediaPath: String?
        var hash: String?
    }

    private func transformService(_ kind: FixtureKind, _ routes: Routes) -> Routes {
        var out: Routes = []
        // qBittorrent: maindata first so per-torrent routes find their names.
        let ordered = routes.sorted { a, b in
            (a.0.path.hasSuffix("/sync/maindata") ? 0 : 1, a.0.path) < (b.0.path.hasSuffix("/sync/maindata") ? 0 : 1, b.0.path)
        }
        for (route, data) in ordered {
            var r = route
            var ctx = Ctx(kind: kind, path: route.path)
            let q = QueryNormalizer.parse(route.query)
            if let id = q.first(where: { $0.0 == "movieId" }).flatMap({ Int($0.1) }) { ctx.movie = movieByRadarrId[id] }
            if let id = q.first(where: { $0.0 == "seriesId" }).flatMap({ Int($0.1) }), kind == .sonarr { ctx.series = seriesBySonarrId[id] }
            if let h = q.first(where: { $0.0 == "hash" })?.1 {
                ctx.hash = h
                r.query = QueryNormalizer.normalize(q.map { $0.0 == "hash" ? ($0.0, scrubber.hash($0.1)) : $0 })
            }
            // Seerr detail pages are rebuilt from the catalog; keep the originals only as mediaInfo sources.
            if kind == .seerr, route.path.range(of: #"^/api/v1/(movie|tv)/\d+$"#, options: .regularExpression) != nil {
                guard let v = FixtureJSON.decode(data) else { continue }
                let isMovie = route.path.contains("/movie/")
                let id = Int(route.path.split(separator: "/").last!)!
                var c = ctx
                if isMovie { c.movie = movieByTmdb[id] } else { c.series = seriesByTmdb[id] }
                if let info = v["mediaInfo"], !info.isNull {
                    let newId = isMovie ? movieByTmdb[id]?.tmdbId : seriesByTmdb[id]?.tmdbId
                    if let newId { graftedMediaInfo["\(isMovie ? "movie" : "tv")/\(newId)"] = shifter.shift(transform(info, key: "mediaInfo", ctx: c)) }
                }
                continue
            }
            if kind == .seerr, route.path == "/api/v1/search" { r.query = "*" }
            guard route.contentType.contains("json"), let v = FixtureJSON.decode(data) else {
                out.append((r, Data(scrubber.scrub(String(decoding: data, as: UTF8.self)).utf8)))
                continue
            }
            let t: JSONValue
            if kind == .qbittorrent { t = qbittorrent(v, ctx: ctx) } else { t = transform(v, key: nil, ctx: ctx) }
            out.append((r, FixtureJSON.encode(shifter.shift(t))))
        }
        out += wildcards(kind, out)
        return out
    }

    private var graftedMediaInfo: [String: JSONValue] = [:]

    func transform(_ v: JSONValue, key: String?, ctx: Ctx) -> JSONValue {
        switch v {
        case .object(let o): return object(o, ctx: ctx)
        case .array(let a): return .array(a.map { transform($0, key: key, ctx: ctx) })
        case .string(let s): return .string(string(s, key: key, ctx: ctx))
        case .number(let n): return number(n, key: key, ctx: ctx)
        default: return v
        }
    }

    private func number(_ n: Double, key: String?, ctx: Ctx) -> JSONValue {
        guard let key else { return .number(n) }
        switch key {
        case "tmdbId", "tmdbid":
            if ctx.kind == .radarr || ctx.movie != nil, let m = movieByTmdb[Int(n)] { return .number(Double(m.tmdbId)) }
            if let s = seriesByTmdb[Int(n)] { return .number(Double(s.tmdbId)) }
            return n == 0 ? .number(0) : .number(0)
        case "tvdbId", "tvdbid":
            if let s = seriesByTvdb[Int(n)] { return .number(Double(s.tvdbId)) }
            return .number(0)
        case "tvMazeId", "tvRageId", "plexId", "tvmazeid", "tvrageid": return .number(0)
        default: return .number(n)
        }
    }

    private func string(_ s: String, key: String?, ctx: Ctx) -> String {
        guard !s.isEmpty else { return s }
        let k = key?.lowercased() ?? ""
        if ["password", "passkey", "apikey", "api_key", "secret", "token", "cookie", "plextoken", "authtoken", "sid", "rss_passkey"].contains(where: { k.contains($0) })
            && !k.contains("expir") {
            return "redacted"
        }
        switch k {
        case "email": return "user.example.invalid"
        case "username", "plexusername", "jellyfinusername", "displayname", "user", "login", "author":
            return userNames[s.lowercased()].map { _ in scrubber.replacePairs(s) } ?? "fixture"
        case "avatar": return ""
        case "imdbid": return imdbMap[s] ?? ""
        case "hostname", "host": return scrubber.host(s)
        case "instancename": return ctx.kind.serviceKind.displayName
        case "mediaurl": return ""
        default: return scrubber.scrub(s)
        }
    }

    private func object(_ o: [String: JSONValue], ctx inCtx: Ctx) -> JSONValue {
        var ctx = inCtx
        var out: [String: JSONValue] = [:]
        func set(_ k: String, _ v: JSONValue) { if o[k] != nil { out[k] = v } }
        func setS(_ k: String, _ v: String) { if let x = o[k], !x.isNull { out[k] = .string(v) } }

        if let id = o["movieId"]?.intValue, ctx.kind == .radarr, let m = movieByRadarrId[id] { ctx.movie = m }
        if let id = o["seriesId"]?.intValue, ctx.kind == .sonarr, let s = seriesBySonarrId[id] { ctx.series = s }

        // Radarr movie
        if ctx.kind == .radarr, let tmdb = o["tmdbId"]?.intValue, o["title"] != nil,
           o["titleSlug"] != nil || o["sortTitle"] != nil || o["cleanTitle"] != nil {
            let m = assignMovie(tmdb: tmdb, year: o["year"]?.intValue, original: nil)
            ctx.movie = m
            let root = o["rootFolderPath"]?.stringValue.map { scrubber.scrub($0) } ?? "/data/media/movies"
            let folder = "\(ReleaseNames.folder(m.title)) (\(m.year))"
            let path = (root.isEmpty ? "/data/media/movies" : root) + "/" + folder
            ctx.mediaPath = path
            setS("title", m.title); setS("originalTitle", m.title); setS("sortTitle", ReleaseNames.sortTitle(m.title))
            setS("cleanTitle", ReleaseNames.cleanTitle(m.title)); setS("titleSlug", "\(m.tmdbId)")
            setS("overview", m.overview); set("year", .number(Double(m.year))); set("tmdbId", .number(Double(m.tmdbId)))
            setS("imdbId", m.imdbId); setS("path", path); setS("folderName", path); setS("rootFolderPath", root)
            setS("studio", m.studio); setS("youTubeTrailerId", ""); setS("website", "")
            set("alternateTitles", []); set("keywords", []); set("genres", .array(m.genres.map { .string($0) }))
            if m.runtime > 0 { set("runtime", .number(Double(m.runtime))) }
            set("images", images(o["images"], poster: m.posterURL, fanart: m.backdropURL, id: o["id"]?.intValue))
            if var col = o["collection"], col.objectValue != nil {
                if col["title"] != nil { col["title"] = .string("\(m.title) Collection") }
                if col["tmdbId"] != nil { col["tmdbId"] = 0 }
                if col["images"] != nil { col["images"] = [] }
                out["collection"] = col
            }
        }
        // Sonarr series
        else if ctx.kind == .sonarr, o["tvdbId"] != nil, o["title"] != nil, o["titleSlug"] != nil || o["seasons"] != nil {
            let s = assignSeries(tvdb: o["tvdbId"]?.intValue, tmdb: o["tmdbId"]?.intValue, year: o["year"]?.intValue, original: nil)
            ctx.series = s
            let root = o["rootFolderPath"]?.stringValue.map { scrubber.scrub($0) } ?? "/data/media/tv"
            let path = (root.isEmpty ? "/data/media/tv" : root) + "/" + ReleaseNames.folder(s.title)
            ctx.mediaPath = path
            setS("title", s.title); setS("sortTitle", ReleaseNames.sortTitle(s.title)); setS("cleanTitle", ReleaseNames.cleanTitle(s.title))
            setS("titleSlug", ReleaseNames.slug(s.title)); setS("overview", s.overview); set("year", .number(Double(s.year)))
            set("tvdbId", .number(Double(s.tvdbId))); set("tmdbId", .number(Double(s.tmdbId))); setS("imdbId", s.imdbId)
            set("tvMazeId", 0); set("tvRageId", 0); setS("network", s.network); setS("path", path); setS("rootFolderPath", root)
            set("alternateTitles", []); set("genres", .array(s.genres.map { .string($0) }))
            set("images", images(o["images"], poster: s.posterURL, fanart: s.backdropURL, id: o["id"]?.intValue))
            if let seasons = o["seasons"]?.arrayValue {
                out["seasons"] = .array(seasons.map { season in
                    var x = transform(season, key: "seasons", ctx: ctx)
                    if x["images"] != nil { x["images"] = [] }
                    return x
                })
            }
        }
        // Sonarr episode
        else if ctx.kind == .sonarr, let ep = o["episodeNumber"]?.intValue, let season = o["seasonNumber"]?.intValue {
            setS("title", "Episode \(ep)")
            setS("overview", "Season \(season), episode \(ep)\(ctx.series.map { " of \($0.title)" } ?? ""). Synthetic fixture entry.")
            set("tvdbId", 0)
            set("images", [])
        }

        // Media files
        if o["relativePath"] != nil {
            let original = o["relativePath"]?.stringValue ?? ""
            let ext = ReleaseNames.fileExtension(original) ?? "mkv"
            let quality = o["quality"]?["quality"]?["name"]?.stringValue ?? "WEBDL-1080p"
            if let m = ctx.movie {
                let rel = "\(ReleaseNames.folder(m.title)) (\(m.year)) \(quality).\(ext)"
                setS("relativePath", rel)
                setS("path", (ctx.mediaPath ?? "/data/media/movies/\(ReleaseNames.folder(m.title)) (\(m.year))") + "/" + rel)
            } else if let s = ctx.series {
                let se = ReleaseNames.seasonEpisode(original)
                let sn = o["seasonNumber"]?.intValue ?? se?.0 ?? 1
                let en = se?.1 ?? 1
                let tag = String(format: "S%02dE%02d", sn, en)
                let rel = String(format: "Season %02d/", sn) + "\(ReleaseNames.folder(s.title)) - \(tag) - Episode \(en) \(quality).\(ext)"
                setS("relativePath", rel)
                setS("path", (ctx.mediaPath ?? "/data/media/tv/\(ReleaseNames.folder(s.title))") + "/" + rel)
            }
            if let scene = o["sceneName"]?.stringValue { setS("sceneName", releaseName(scene, ctx: ctx)) }
            setS("releaseGroup", "SYNTH"); setS("originalFilePath", "")
        }

        // History / blocklist
        if let source = o["sourceTitle"]?.stringValue {
            setS("sourceTitle", releaseName(source, ctx: ctx))
            if let data = o["data"]?.objectValue { out["data"] = historyData(data, ctx: ctx) }
            setS("indexer", indexerName(o["indexer"]?.stringValue, id: o["indexerId"]?.intValue))
            setS("message", scrubber.scrub(o["message"]?.stringValue ?? ""))
        }
        // Queue
        if o["downloadId"] != nil, o["sizeleft"] != nil || o["trackedDownloadState"] != nil || o["trackedDownloadStatus"] != nil {
            let title = o["title"]?.stringValue ?? ""
            let release = releaseName(title, ctx: ctx)
            setS("title", release)
            setS("outputPath", "/data/torrents/complete/\(release)")
            setS("downloadClient", "qBittorrent")
            setS("indexer", indexerName(o["indexer"]?.stringValue, id: nil))
            if let msgs = o["statusMessages"]?.arrayValue {
                out["statusMessages"] = .array(msgs.map { m in
                    var x = transform(m, key: "statusMessages", ctx: ctx)
                    if let t = m["title"]?.stringValue { x["title"] = .string(releaseName(t, ctx: ctx)) }
                    return x
                })
            }
        }
        // Logs (free text: regenerate)
        if ctx.path.hasSuffix("/log"), o["message"] != nil, o["level"] != nil || o["time"] != nil {
            setS("message", Self.logLine(o["id"]?.intValue ?? 0, kind: ctx.kind))
            setS("exception", ""); setS("exceptionType", "")
        }
        // System status
        if ctx.path.hasSuffix("/system/status") {
            setS("startupPath", "/app/bin"); setS("appData", "/config"); setS("instanceName", ctx.kind.serviceKind.displayName)
        }
        // Root folders
        if o["unmappedFolders"] != nil { set("unmappedFolders", []) }
        // Tags ({id, label})
        if let l = o["label"]?.stringValue, o["id"] != nil, o.count <= 4 { setS("label", label(l, id: o["id"]?.intValue)) }
        // Prowlarr
        if ctx.kind == .prowlarr {
            if o["definitionName"] != nil, o["fields"] != nil, let id = o["id"]?.intValue {
                let name = indexerNames[id] ?? "Tracker"
                let host = "\(ReleaseNames.slug(name)).example.invalid"
                setS("name", name); setS("definitionName", ReleaseNames.slug(name)); setS("sortName", ReleaseNames.slug(name))
                setS("description", "Synthetic \(o["privacy"]?.stringValue ?? "public") indexer for fixtures.")
                setS("infoLink", "https://wiki.servarr.com/prowlarr/supported-indexers")
                set("indexerUrls", .array([.string("https://\(host)/")])); set("legacyUrls", [])
                out["fields"] = fields(o["fields"], ctx: ctx, implementation: "indexer", host: host)
            } else if o["fields"] != nil {
                let impl = o["implementation"]?.stringValue ?? ""
                out["fields"] = fields(o["fields"], ctx: ctx, implementation: impl.lowercased(), host: "")
                if let n = o["name"]?.stringValue { setS("name", Self.safeLabels.contains(n.lowercased()) || n == impl ? n : (impl.isEmpty ? "Application" : impl)) }
            }
            if o["indexerName"] != nil { setS("indexerName", indexerName(o["indexerName"]?.stringValue, id: o["indexerId"]?.intValue)) }
            if ctx.path.hasSuffix("/history"), let data = o["data"]?.objectValue { out["data"] = prowlarrData(data, ctx: ctx) }
            if let hosts = o["hosts"]?.arrayValue {
                out["hosts"] = .array(hosts.map { h in
                    var x = transform(h, key: "hosts", ctx: ctx)
                    if let s = h["host"]?.stringValue { x["host"] = .string(scrubber.host(s)) }
                    return x
                })
            }
        }
        // Seerr
        if ctx.kind == .seerr {
            if o["permissions"] != nil, let id = o["id"]?.intValue, o["userType"] != nil || o["displayName"] != nil {
                let name = userName(id)
                setS("email", "\(name.lowercased()).example.invalid"); setS("displayName", name)
                setS("plexUsername", name.lowercased()); setS("jellyfinUsername", name.lowercased()); setS("username", name.lowercased())
                setS("avatar", ""); set("plexId", o["plexId"].map { $0.isNull ? .null : .number(Double(100_000 + id)) } ?? .null)
                setS("jellyfinUserId", ""); setS("jellyfinDeviceId", ""); setS("plexToken", "")
            }
            if let type = o["mediaType"]?.stringValue, let tmdb = o["tmdbId"]?.intValue, o["status"] != nil {
                if type == "movie" {
                    let m = assignMovie(tmdb: tmdb, year: nil, original: nil)
                    ctx.movie = m
                    set("tmdbId", .number(Double(m.tmdbId))); set("imdbId", .string(m.imdbId))
                    if let tv = o["tvdbId"], !tv.isNull { out["tvdbId"] = .null }
                    setS("externalServiceSlug", "\(m.tmdbId)"); setS("serviceUrl", "http://radarr:7878/movie/\(m.tmdbId)")
                } else {
                    let s = assignSeries(tvdb: o["tvdbId"]?.intValue, tmdb: tmdb, year: nil, original: nil)
                    ctx.series = s
                    set("tmdbId", .number(Double(s.tmdbId))); set("tvdbId", .number(Double(s.tvdbId)))
                    if let i = o["imdbId"], !i.isNull { out["imdbId"] = .string(s.imdbId) }
                    setS("externalServiceSlug", ReleaseNames.slug(s.title)); setS("serviceUrl", "http://sonarr:8989/series/\(ReleaseNames.slug(s.title))")
                }
                setS("externalServiceSlug4k", ""); setS("serviceUrl4k", ""); setS("mediaUrl", ""); setS("mediaUrl4k", "")
                for k in ["ratingKey", "ratingKey4k", "jellyfinMediaId", "jellyfinMediaId4k"] where o[k] != nil { out[k] = .null }
            }
            if ctx.path.hasPrefix("/api/v1/issue"), o["message"] != nil, o["user"] != nil || o["createdAt"] != nil {
                setS("message", "Synthetic issue comment #\(o["id"]?.intValue ?? 0).")
            }
            if o["title"] != nil, o["externalId"] != nil || o["timeLeft"] != nil {
                setS("title", releaseName(o["title"]?.stringValue ?? "", ctx: ctx))
            }
            if o["activeDirectory"] != nil || o["rootFolder"] != nil {
                if let d = o["activeDirectory"]?.stringValue { setS("activeDirectory", scrubber.scrub(d)) }
            }
            if o["hostname"] != nil { setS("hostname", ctx.path.contains("sonarr") ? "sonarr" : "radarr") }
        }

        for (k, v) in o where out[k] == nil { out[k] = transform(v, key: k, ctx: ctx) }
        return .object(out)
    }

    private func images(_ v: JSONValue?, poster: String, fanart: String, id: Int?) -> JSONValue {
        guard let list = v?.arrayValue else { return v ?? [] }
        let kept = list.compactMap { img -> JSONValue? in
            guard var i = img.objectValue, let type = i["coverType"]?.stringValue else { return nil }
            let remote: String
            switch type {
            case "poster": remote = poster
            case "fanart": remote = fanart
            default: return nil
            }
            i["remoteUrl"] = .string(remote)
            if i["url"] != nil { i["url"] = .string("/MediaCover/\(id ?? 0)/\(type).jpg") }
            return .object(i)
        }
        return .array(kept)
    }

    private func indexerName(_ original: String?, id: Int?) -> String {
        if let id, let n = indexerNames[id] { return n }
        guard let original, !original.isEmpty else { return original ?? "" }
        let r = scrubber.replacePairs(original)
        if r != original { return r }
        // An indexer Prowlarr no longer has: name it after its position.
        let n = "Tracker " + String(UnicodeScalar(UInt8(65 + (indexerNames.count + abs(original.hashValue % 7)) % 26)))
        scrubber.add(original, n, minLength: 3)
        needles.insert(original.lowercased()); denyNames.insert(original.lowercased())
        return n
    }

    private func fields(_ v: JSONValue?, ctx: Ctx, implementation: String, host: String) -> JSONValue {
        guard let list = v?.arrayValue else { return v ?? [] }
        return .array(list.map { f in
            guard var o = f.objectValue else { return f }
            let name = (o["name"]?.stringValue ?? "").lowercased()
            switch o["value"] ?? .null {
            case .string(let s):
                if s.isEmpty { break }
                if name == "definitionfile" { o["value"] = .string(host.split(separator: ".").first.map(String.init) ?? "indexer") }
                else if name.contains("url") {
                    let target = name.contains("prowlarr") ? "http://prowlarr:9696"
                        : implementation.contains("sonarr") ? "http://sonarr:8989"
                        : implementation.contains("radarr") ? "http://radarr:7878"
                        : host.isEmpty ? "http://service.example.invalid" : "https://\(host)/"
                    o["value"] = .string(target)
                } else if name == "host" { o["value"] = .string("qbittorrent") }
                else if ["syncLevel", "category", "moviecategory", "tvcategory"].contains(name) { o["value"] = .string(scrubber.scrub(s)) }
                else { o["value"] = .string("") }
            case .array(let a) where a.contains(where: { $0.stringValue != nil && $0.intValue == nil }):
                o["value"] = []
            default: break
            }
            for (k, x) in o where k != "value" { o[k] = transform(x, key: k, ctx: ctx) }
            return .object(o)
        })
    }

    /// Radarr/Sonarr history `data`: free-form, so only known keys survive.
    private func historyData(_ d: [String: JSONValue], ctx: Ctx) -> JSONValue {
        var out: [String: JSONValue] = [:]
        for (k, v) in d {
            let s = v.stringValue ?? ""
            switch k {
            case "indexer": out[k] = .string(indexerName(s, id: nil))
            case "downloadClient", "downloadClientName": out[k] = .string(s.isEmpty ? s : "qBittorrent")
            case "releaseGroup": out[k] = .string(s.isEmpty ? s : "SYNTH")
            case "guid": guid += 1; out[k] = .string(s.isEmpty ? s : "fixture-guid-\(guid)")
            case "downloadUrl", "nzbInfoUrl", "infoUrl", "magnetUrl": out[k] = .string(s.isEmpty ? s : "https://tracker-a.example.invalid/download/\(guid)")
            case "torrentInfoHash": out[k] = .string(s.isEmpty ? s : scrubber.hash(s))
            case "tmdbId", "tvdbId", "tvRageId", "tvMazeId": out[k] = .string("0")
            case "imdbId": out[k] = .string(imdbMap[s] ?? "")
            case "droppedPath", "importedPath", "path", "sourcePath", "downloadPath":
                let name = ReleaseNames.fileExtension(s).map { _ in s.split(separator: "/").last.map(String.init) ?? s } ?? s
                let release = releaseName(String(name.split(separator: "/").last ?? ""), ctx: ctx)
                out[k] = .string(s.isEmpty ? s : (k == "importedPath" ? (ctx.mediaPath ?? "/data/media") + "/" + release : "/data/torrents/complete/" + release))
            case "size", "protocol", "age", "ageHours", "ageMinutes", "publishedDate", "indexerFlags", "releaseType", "customFormatScore",
                 "customFormats", "movieMatchType", "seriesMatchType", "releaseSource", "preferredWordScore", "fileId", "reason",
                 "downloadForced", "languages", "isUpgrade", "fullSeason", "downloadId":
                out[k] = transform(v, key: k, ctx: ctx)
            case "message": out[k] = .string(scrubber.scrub(s))
            default: out[k] = v.isNull ? .null : .string("")
            }
        }
        return .object(out)
    }

    /// Prowlarr history `data` carries raw search queries: regenerate them.
    private func prowlarrData(_ d: [String: JSONValue], ctx: Ctx) -> JSONValue {
        var out: [String: JSONValue] = [:]
        for (k, v) in d {
            let s = v.stringValue ?? ""
            switch k {
            case "query", "term":
                out[k] = .string(s.isEmpty ? s : SyntheticCatalog.movies[robinIndex(SyntheticCatalog.movies.count)].title)
            case "title", "grabTitle", "releaseTitle": out[k] = .string(s.isEmpty ? s : releaseName(s, ctx: ctx))
            case "host": out[k] = .string(s.isEmpty ? s : scrubber.host(s))
            case "url", "referer": out[k] = .string(s.isEmpty ? s : "https://tracker-a.example.invalid/")
            case "queryType", "categories", "source", "elapsedTime", "successful", "limit", "offset", "grabMethod", "queryResults",
                 "publishedDate", "cached", "indexerFlags", "downloadClient", "downloadClientName", "season", "episode", "year", "genre":
                out[k] = transform(v, key: k, ctx: ctx)
            case "imdbId": out[k] = .string(imdbMap[s] ?? "")
            default: out[k] = v.isNull ? .null : .string("")
            }
        }
        return .object(out)
    }

    static func logLine(_ id: Int, kind: FixtureKind) -> String {
        let lines: [String]
        switch kind {
        case .radarr: lines = ["RSS Sync Completed. Reports found: 100, Reports grabbed: 0", "Housekeeping completed", "Scheduled task: Refresh Monitored Downloads", "Importing movie file", "Checking for updates", "Searching indexers for missing movies", "Movie refresh completed"]
        case .sonarr: lines = ["RSS Sync Completed. Reports found: 75, Reports grabbed: 1", "Housekeeping completed", "Episode file imported", "Refreshing series information", "Checking for updates", "Searching for missing episodes"]
        case .prowlarr: lines = ["Indexer sync completed", "Searching indexers", "Housekeeping completed", "Application indexer sync", "Checking indexer health"]
        default: lines = ["Started", "Completed", "Checking for updates"]
        }
        return lines[abs(id) % lines.count]
    }

    // MARK: - qBittorrent

    private func torrentName(_ original: String, hash: String) -> (String, Either) {
        if let t = torrentNames[original] { return (t.name, t.entry) }
        var ctx = Ctx(kind: .qbittorrent, path: "")
        let e = matchLibrary(original)
        switch e { case .movie(let m): ctx.movie = m; case .series(let s): ctx.series = s }
        let name = releaseNames[original] ?? releaseName(original, ctx: ctx)
        torrentNames[original] = (name, e)
        return (name, e)
    }

    private var hashToName: [String: String] = [:]

    private func qbittorrent(_ v: JSONValue, ctx: Ctx) -> JSONValue {
        let p = ctx.path
        if p.hasSuffix("/sync/maindata") {
            guard var o = v.objectValue else { return v }
            if let ts = o["torrents"]?.objectValue {
                var nt: [String: JSONValue] = [:]
                for (hash, t) in ts { nt[scrubber.hash(hash)] = torrent(t, hash: hash) }
                o["torrents"] = .object(nt)
            }
            if let tr = o["trackers"]?.objectValue {
                var out: [String: JSONValue] = [:]
                for (url, hashes) in tr {
                    let new = trackerURL(url)
                    let hs = (hashes.arrayValue ?? []).map { JSONValue.string(scrubber.hash($0.stringValue ?? "")) }
                    out[new] = .array((out[new]?.arrayValue ?? []) + hs)
                }
                o["trackers"] = .object(out)
            }
            if let cats = o["categories"]?.objectValue {
                var out: [String: JSONValue] = [:]
                for (name, c) in cats {
                    var x = transform(c, key: "categories", ctx: ctx)
                    let n = category(name)
                    if x["name"] != nil { x["name"] = .string(n) }
                    out[n] = x
                }
                o["categories"] = .object(out)
            }
            if let tags = o["tags"]?.arrayValue { o["tags"] = .array(tags.map { .string(label($0.stringValue ?? "", id: nil)) }) }
            if var s = o["server_state"]?.objectValue {
                if s["last_external_address_v4"] != nil { s["last_external_address_v4"] = "203.0.113.1" }
                if s["last_external_address_v6"] != nil { s["last_external_address_v6"] = "2001:db8::1" }
                o["server_state"] = transform(.object(s), key: "server_state", ctx: ctx)
            }
            return .object(o)
        }
        let name = ctx.hash.flatMap { hashToName[$0.lowercased()] } ?? "Torrent"
        if p.hasSuffix("/torrents/properties"), var o = v.objectValue {
            for k in ["comment", "created_by"] where o[k] != nil { o[k] = "" }
            for k in ["hash", "infohash_v1"] where o[k]?.stringValue?.isEmpty == false { o[k] = .string(scrubber.hash(o[k]!.stringValue!)) }
            if let h2 = o["infohash_v2"]?.stringValue, !h2.isEmpty { o["infohash_v2"] = .string(scrubber.hash64(h2)) }
            if o["name"] != nil { o["name"] = .string(name) }
            return transform(.object(o), key: nil, ctx: ctx)
        }
        if p.hasSuffix("/torrents/files"), let files = v.arrayValue {
            var used = Set<String>()
            return .array(files.map { f in
                guard var o = f.objectValue, let orig = o["name"]?.stringValue else { return f }
                let base = String(orig.split(separator: "/").last ?? "")
                let ext = ReleaseNames.fileExtension(base)
                var file: String
                if let tag = ReleaseNames.episodeTag(base), ext != nil {
                    file = releaseNameFromTorrent(name, tag: tag) + "." + ext!
                } else {
                    file = name + (ext.map { "." + $0 } ?? "")
                }
                var n = 2
                let stem = file
                while used.contains(file) { file = stem.replacingOccurrences(of: ".\(ext ?? "")", with: "") + " (\(n))" + (ext.map { "." + $0 } ?? ""); n += 1 }
                used.insert(file)
                o["name"] = .string(orig.contains("/") ? name + "/" + file : file)
                return transform(.object(o), key: nil, ctx: ctx)
            })
        }
        if p.hasSuffix("/torrents/trackers"), let list = v.arrayValue {
            return .array(list.map { t in
                guard var o = t.objectValue else { return t }
                if let u = o["url"]?.stringValue { o["url"] = .string(trackerURL(u)) }
                if o["msg"]?.stringValue?.isEmpty == false { o["msg"] = "" }
                return transform(.object(o), key: nil, ctx: ctx)
            })
        }
        if p.hasSuffix("/torrents/webseeds"), let list = v.arrayValue {
            return .array(list.enumerated().map { i, _ in ["url": .string("https://seed.example.invalid/\(i + 1)")] })
        }
        if p.hasSuffix("/sync/torrentPeers"), var o = v.objectValue {
            if let peers = o["peers"]?.objectValue {
                var out: [String: JSONValue] = [:]
                for (key, peer) in peers {
                    var x = transform(peer, key: "peers", ctx: ctx)
                    let ip = peer["ip"]?.stringValue ?? ""
                    let newIP = ip.contains(":") ? scrubber.ip6(ip) : scrubber.ip(ip)
                    if x["ip"] != nil { x["ip"] = .string(newIP) }
                    if x["files"] != nil { x["files"] = "" }
                    let port = key.split(separator: ":").last.map(String.init) ?? "6881"
                    out[newIP.contains(":") ? "[\(newIP)]:\(port)" : "\(newIP):\(port)"] = x
                }
                o["peers"] = .object(out)
            }
            return transform(.object(o), key: nil, ctx: ctx)
        }
        if p.hasSuffix("/app/preferences"), let o = v.objectValue {
            var out: [String: JSONValue] = [:]
            let sensitive = ["password", "username", "email", "mail", "smtp", "proxy", "dyndns", "domain", "url", "ip", "address",
                             "interface", "key", "token", "secret", "cert", "ssl", "rss", "program", "banned", "cookie", "host",
                             "dns", "announce", "custom", "whitelist", "subnet", "list", "name", "header", "i2p"]
            for (k, x) in o {
                let lk = k.lowercased()
                if case .string(let s) = x, !s.isEmpty {
                    if lk.contains("path") || lk.contains("dir") || lk.contains("folder") { out[k] = .string(scrubber.scrub(s)); continue }
                    if sensitive.contains(where: { lk.contains($0) }) { out[k] = ""; continue }
                }
                if lk.contains("scan_dirs"), x.objectValue != nil { out[k] = .object([:]); continue }
                out[k] = transform(x, key: k, ctx: ctx)
            }
            return .object(out)
        }
        if p.hasSuffix("/log/main"), let list = v.arrayValue {
            let msgs = ["qBittorrent was started", "Torrent added", "Torrent download finished", "Trying to listen on the given IP address",
                        "Successfully listening on IP", "UPnP / NAT-PMP support: ON", "Peer ID", "Web UI: Now listening"]
            return .array(list.map { e in
                guard var o = e.objectValue else { return e }
                o["message"] = .string(msgs[abs(o["id"]?.intValue ?? 0) % msgs.count])
                return transform(.object(o), key: nil, ctx: ctx)
            })
        }
        return transform(v, key: nil, ctx: ctx)
    }

    private func releaseNameFromTorrent(_ name: String, tag: String) -> String {
        if let t = ReleaseNames.episodeTag(name) { return name.replacingOccurrences(of: t, with: tag) }
        return name + " " + tag
    }

    private func torrent(_ t: JSONValue, hash: String) -> JSONValue {
        guard var o = t.objectValue else { return t }
        let original = o["name"]?.stringValue ?? hash
        let (name, _) = torrentName(original, hash: hash)
        let nh = scrubber.hash(hash)
        hashToName[hash.lowercased()] = name
        let save = scrubber.scrub(o["save_path"]?.stringValue ?? "/data/torrents")
        func withName(_ key: String) {
            guard let p = o[key]?.stringValue, !p.isEmpty else { return }
            let ext = ReleaseNames.fileExtension(p)
            o[key] = .string(save + "/" + name + (ext.map { "." + $0 } ?? ""))
        }
        o["name"] = .string(name)
        o["save_path"] = .string(save)
        withName("content_path"); withName("root_path")
        if let d = o["download_path"]?.stringValue, !d.isEmpty { o["download_path"] = .string(scrubber.scrub(d)) }
        let tracker = trackerURL(o["tracker"]?.stringValue ?? "")
        if o["tracker"] != nil { o["tracker"] = .string(tracker) }
        if o["magnet_uri"] != nil {
            let dn = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
            let tr = tracker.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? tracker
            o["magnet_uri"] = .string("magnet:?xt=urn:btih:\(nh)&dn=\(dn)" + (tracker.isEmpty ? "" : "&tr=\(tr)"))
        }
        for k in ["comment", "created_by"] where o[k] != nil { o[k] = "" }
        if o["infohash_v1"]?.stringValue?.isEmpty == false { o["infohash_v1"] = .string(nh) }
        if let h2 = o["infohash_v2"]?.stringValue, !h2.isEmpty { o["infohash_v2"] = .string(scrubber.hash64(h2)) }
        if let c = o["category"]?.stringValue { o["category"] = .string(category(c)) }
        if let tags = o["tags"]?.stringValue, !tags.isEmpty {
            o["tags"] = .string(tags.split(separator: ",").map { label($0.trimmingCharacters(in: .whitespaces), id: nil) }.joined(separator: ", "))
        }
        var out: [String: JSONValue] = [:]
        let fixed: Set<String> = ["name", "save_path", "content_path", "root_path", "tracker", "magnet_uri", "infohash_v1", "infohash_v2", "category", "tags"]
        for (k, v) in o { out[k] = fixed.contains(k) ? v : transform(v, key: k, ctx: Ctx(kind: .qbittorrent, path: "")) }
        return .object(out)
    }

    // MARK: - Synthesized routes

    private func wildcards(_ kind: FixtureKind, _ routes: Routes) -> Routes {
        let emptyPage = FixtureJSON.encode(["page": 1, "pageSize": 50, "sortKey": "date", "sortDirection": "descending", "totalRecords": 0, "records": []])
        let empty = Data("[]".utf8)
        func copy(_ path: String) -> Data? { routes.first { $0.0.path == path }?.1 }
        switch kind {
        case .radarr:
            var r: Routes = [(Route(path: "/api/v3/moviefile", query: "*", body: ""), empty),
                             (Route(path: "/api/v3/history/movie", query: "*", body: ""), empty),
                             (Route(path: "/api/v3/release", query: "*", body: ""), empty),
                             (Route(path: "/api/v3/history", query: "*", body: ""), emptyPage)]
            if let movies = copy("/api/v3/movie") { r.append((Route(path: "/api/v3/movie/lookup", query: "*", body: ""), movies)) }
            return r
        case .sonarr:
            var r: Routes = [(Route(path: "/api/v3/episode", query: "*", body: ""), empty),
                             (Route(path: "/api/v3/episodefile", query: "*", body: ""), empty),
                             (Route(path: "/api/v3/history/series", query: "*", body: ""), empty),
                             (Route(path: "/api/v3/release", query: "*", body: ""), empty),
                             (Route(path: "/api/v3/history", query: "*", body: ""), emptyPage)]
            if let series = copy("/api/v3/series") { r.append((Route(path: "/api/v3/series/lookup", query: "*", body: ""), series)) }
            return r
        case .qbittorrent:
            var r: Routes = [(Route(path: "/api/v2/torrents/webseeds", query: "*", body: ""), empty),
                             (Route(path: "/api/v2/torrents/files", query: "*", body: ""), empty),
                             (Route(path: "/api/v2/torrents/trackers", query: "*", body: ""), empty)]
            if let props = routes.first(where: { $0.0.path == "/api/v2/torrents/properties" }) {
                r.append((Route(path: "/api/v2/torrents/properties", query: "*", body: ""), props.1))
            }
            return r
        case .seerr, .prowlarr:
            return []
        }
    }

    /// Seerr media pages, discover rows, search and recommendations built from catalog details.
    private func buildSeerrCatalog(_ routes: Routes, details: Routes) -> Routes {
        var out = routes.filter { r in !r.0.path.hasPrefix("/api/v1/discover/") && r.0.path != "/api/v1/search" }
        var results: [String: JSONValue] = [:]
        for (route, data) in details {
            guard var d = FixtureJSON.decode(data), let id = d["id"]?.intValue else { continue }
            let isMovie = route.path.contains("/movie/")
            let key = "\(isMovie ? "movie" : "tv")/\(id)"
            if isMovie, let c = SyntheticCatalog.movies.first(where: { $0.tmdbId == id }) { d["overview"] = .string(c.overview) }
            if !isMovie, let c = SyntheticCatalog.series.first(where: { $0.tmdbId == id }) { d["overview"] = .string(c.overview) }
            if d["tagline"] != nil { d["tagline"] = "" }
            if d["onUserWatchlist"] != nil { d["onUserWatchlist"] = false }
            if var credits = d["credits"]?.objectValue {
                credits["cast"] = .array(Array((credits["cast"]?.arrayValue ?? []).prefix(12)))
                credits["crew"] = .array(Array((credits["crew"]?.arrayValue ?? []).filter {
                    ["Director", "Screenplay", "Writer", "Producer", "Creator", "Original Music Composer"].contains($0["job"]?.stringValue ?? "")
                }.prefix(8)))
                d["credits"] = .object(credits)
            }
            if let v = d["relatedVideos"]?.arrayValue { d["relatedVideos"] = .array(Array(v.prefix(3))) }
            // Per-country lists are huge: keep the US entry only.
            let us = { (x: JSONValue) in x["iso_3166_1"]?.stringValue == "US" }
            if let w = d["watchProviders"]?.arrayValue { d["watchProviders"] = .array(w.filter(us)) }
            if let r = d["releases"]?["results"]?.arrayValue { d["releases"]?["results"] = .array(r.filter(us)) }
            if let k = d["keywords"]?.arrayValue { d["keywords"] = .array(Array(k.prefix(6))) }
            if let s = d["seasons"]?.arrayValue { d["seasons"] = .array(s.map { var x = $0; if x["overview"] != nil { x["overview"] = "" }; return x }) }
            for k in ["lastEpisodeToAir", "nextEpisodeToAir"] {
                if var e = d[k], e.objectValue != nil { e["overview"] = ""; e["name"] = .string("Episode \(e["episodeNumber"]?.intValue ?? 1)"); d[k] = e }
            }
            if let info = graftedMediaInfo[key] { d["mediaInfo"] = info } else if d["mediaInfo"] != nil { d["mediaInfo"] = .null }
            out.append((Route(path: route.path, body: ""), FixtureJSON.encode(d)))
            results[key] = mediaResult(d, isMovie: isMovie)
        }
        func page(_ items: [JSONValue]) -> Data {
            FixtureJSON.encode(["page": 1, "totalPages": 1, "totalResults": .number(Double(items.count)), "results": .array(items)])
        }
        let movies = SyntheticCatalog.movies.compactMap { results["movie/\($0.tmdbId)"] }
        let series = SyntheticCatalog.series.compactMap { results["tv/\($0.tmdbId)"] }
        guard !movies.isEmpty || !series.isEmpty else { return out }
        let byRating = { (a: JSONValue, b: JSONValue) in (a["voteAverage"]?.doubleValue ?? 0) > (b["voteAverage"]?.doubleValue ?? 0) }
        let byDate = { (a: JSONValue, b: JSONValue) in
            (a["releaseDate"]?.stringValue ?? a["firstAirDate"]?.stringValue ?? "") > (b["releaseDate"]?.stringValue ?? b["firstAirDate"]?.stringValue ?? "")
        }
        var trending: [JSONValue] = []
        for i in 0..<10 { if i < movies.count { trending.append(movies[(i * 7) % movies.count]) }; if i < series.count { trending.append(series[(i * 5) % series.count]) } }
        let q = "language=en&page=1"
        out.append((Route(path: "/api/v1/discover/trending", query: q, body: ""), page(trending)))
        out.append((Route(path: "/api/v1/discover/movies", query: q, body: ""), page(Array(movies.sorted(by: byRating).prefix(20)))))
        out.append((Route(path: "/api/v1/discover/movies/upcoming", query: q, body: ""), page(Array(movies.sorted(by: byDate).prefix(20)))))
        out.append((Route(path: "/api/v1/discover/tv", query: q, body: ""), page(Array(series.sorted(by: byRating).prefix(20)))))
        out.append((Route(path: "/api/v1/discover/tv/upcoming", query: q, body: ""), page(Array(series.sorted(by: byDate).prefix(20)))))
        out.append((Route(path: "/api/v1/search", query: "*", body: ""), page(Array(trending.prefix(20)))))
        out.append((Route(path: "/api/v1/movie/*/recommendations", query: "*", body: ""), page(Array(movies.reversed().prefix(20)))))
        out.append((Route(path: "/api/v1/tv/*/recommendations", query: "*", body: ""), page(Array(series.reversed().prefix(20)))))
        return out
    }

    private func mediaResult(_ d: JSONValue, isMovie: Bool) -> JSONValue {
        var r: [String: JSONValue] = [
            "id": d["id"] ?? 0, "mediaType": .string(isMovie ? "movie" : "tv"), "adult": false,
            "overview": d["overview"] ?? "", "posterPath": d["posterPath"] ?? .null, "backdropPath": d["backdropPath"] ?? .null,
            "voteAverage": d["voteAverage"] ?? 0, "voteCount": d["voteCount"] ?? 0, "popularity": d["popularity"] ?? 0,
            "originalLanguage": d["originalLanguage"] ?? "en",
            "genreIds": .array((d["genres"]?.arrayValue ?? []).compactMap { $0["id"] })
        ]
        if isMovie {
            r["title"] = d["title"]; r["originalTitle"] = d["originalTitle"]; r["releaseDate"] = d["releaseDate"]; r["video"] = false
        } else {
            r["name"] = d["name"]; r["originalName"] = d["originalName"]; r["firstAirDate"] = d["firstAirDate"]
            r["originCountry"] = d["originCountry"] ?? []
        }
        if let info = d["mediaInfo"], !info.isNull {
            var m = info
            m["requests"] = nil
            r["mediaInfo"] = m
        }
        return .object(r)
    }

    /// Prowlarr search results synthesized from the catalog and the (anonymized) indexers.
    private func prowlarrSearch(_ routes: Routes) -> Routes {
        let indexers = routes.first { $0.0.path == "/api/v1/indexer" }.flatMap { FixtureJSON.decode($0.1)?.arrayValue } ?? []
        let ixs = indexers.compactMap { i -> (Int, String)? in
            guard let id = i["id"]?.intValue, let n = i["name"]?.stringValue else { return nil }
            return (id, n)
        }
        guard !ixs.isEmpty else { return [] }
        var rng = SeededRandom(seed: options.seed)
        var results: [JSONValue] = []
        let qualities = ["2160p.UHD.BluRay.x265.HDR", "1080p.BluRay.x264", "1080p.WEB-DL.DDP5.1.H.264", "720p.WEBRip.AAC"]
        for (i, m) in SyntheticCatalog.movies.prefix(24).enumerated() {
            let (id, name) = ixs[i % ixs.count]
            let title = "\(Scrubber.plain(m.title).replacingOccurrences(of: " ", with: ".")).\(m.year).\(qualities[i % qualities.count])-SYNTH"
            let hours = Double(Int(rng.next() % 2000) + 1)
            results.append([
                "guid": .string("https://\(ReleaseNames.slug(name)).example.invalid/details/\(1000 + i)"),
                "age": .number((hours / 24).rounded(.down)), "ageHours": .number(hours), "ageMinutes": .number(hours * 60),
                "size": .number(Double(1_500_000_000 + Int(rng.next() % 40_000_000_000))), "files": 1,
                "grabs": .number(Double(rng.next() % 500)), "indexerId": .number(Double(id)), "indexer": .string(name),
                "title": .string(title), "sortTitle": .string(ReleaseNames.sortTitle(m.title)),
                "imdbId": .number(Double(Int(m.imdbId.dropFirst(2)) ?? 0)), "tmdbId": .number(Double(m.tmdbId)),
                "publishDate": .string(Date(timeInterval: -hours * 3600, since: options.anchor).formatted(.iso8601)),
                "downloadUrl": .string("https://\(ReleaseNames.slug(name)).example.invalid/download/\(1000 + i)"),
                "infoUrl": .string("https://\(ReleaseNames.slug(name)).example.invalid/details/\(1000 + i)"),
                "infoHash": .string(SeededRandom.hash40(options.seed &+ 99, i)),
                "categories": [["id": 2000, "name": "Movies"]], "seeders": .number(Double(rng.next() % 300)),
                "leechers": .number(Double(rng.next() % 40)), "protocol": "torrent", "fileName": .string(title + ".torrent")
            ])
        }
        return [(Route(path: "/api/v1/search", query: "*", body: ""), FixtureJSON.encode(.array(results)))]
    }

    // MARK: - Final pass & leak check

    /// Last line of defense on every body: no `@`, no 32-hex keys, no recorded secrets.
    private func finalPass(_ data: Data, _ route: Route) -> Data {
        var s = String(decoding: data, as: UTF8.self)
        for secret in options.secrets where secret.count >= 6 { s = s.replacingOccurrences(of: secret, with: "redacted") }
        if s.contains("@") { s = s.replacingOccurrences(of: "@", with: " at ") }
        s = scrubber.replace(Scrubber.hex32Regex, in: s) { _ in "redacted" }
        return Data(s.utf8)
    }

    /// Every recorded sensitive string (names, titles, torrent and indexer names…), catalog titles excluded.
    /// Only ever hashed before being written anywhere.
    public var sensitiveNames: [String] {
        let catalogTitles = Self.catalogTitles
        return needles.filter { $0.count >= 4 && !catalogTitles.contains($0) && !Self.safeLabels.contains($0) && !Self.publicWords.contains($0) }.sorted()
    }

    /// Recorded sensitive strings that still appear in the output (should be empty).
    public func leaks(in output: [FixtureKind: Routes]) -> [String] {
        let catalogTitles = Self.catalogTitles
        _ = catalogTitles
        let checks = sensitiveNames
        let matcher = MultiMatcher(checks)
        var found: [String] = []
        for (kind, routes) in output {
            for (route, data) in routes {
                let s = String(decoding: data, as: UTF8.self).lowercased()
                for i in matcher.matches(in: s).sorted() {
                    let n = checks[i]
                    found.append("\(kind.rawValue) \(route.path): \(n.prefix(3))… (\(n.count) chars)")
                }
            }
        }
        return found
    }
}

/// Aho-Corasick over UTF-8 bytes: finds which of many patterns occur in a text in one pass.
public struct MultiMatcher: Sendable {
    private var next: [[UInt8: Int32]] = [[:]]
    private var fail: [Int32] = [0]
    private var out: [[Int]] = [[]]
    private var lengths: [Int] = []

    public init(_ patterns: [String]) {
        lengths = patterns.map { $0.utf8.count }
        for (i, p) in patterns.enumerated() {
            var node = 0
            for b in p.utf8 {
                if let n = next[node][b] { node = Int(n); continue }
                next.append([:]); fail.append(0); out.append([])
                next[node][b] = Int32(next.count - 1)
                node = next.count - 1
            }
            out[node].append(i)
        }
        var queue: [Int] = []
        for (_, c) in next[0] { queue.append(Int(c)) }
        var head = 0
        while head < queue.count {
            let u = queue[head]; head += 1
            for (b, v) in next[u] {
                let vi = Int(v)
                var f = Int(fail[u])
                while f != 0 && next[f][b] == nil { f = Int(fail[f]) }
                let target = next[f][b].map(Int.init) ?? 0
                fail[vi] = Int32(target == vi ? 0 : target)
                out[vi] += out[Int(fail[vi])]
                queue.append(vi)
            }
        }
    }

    /// Indices of the patterns found in `text` as whole words (not preceded or followed by an ASCII letter or digit).
    public func matches(in text: String) -> Set<Int> {
        var found = Set<Int>()
        var node = 0
        let bytes = Array(text.utf8)
        func isWord(_ b: UInt8) -> Bool { (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
        for (i, b) in bytes.enumerated() {
            while node != 0 && next[node][b] == nil { node = Int(fail[node]) }
            node = next[node][b].map(Int.init) ?? 0
            for p in out[node] where !found.contains(p) {
                let len = lengths[p]
                let start = i - len + 1
                if start > 0, isWord(bytes[start - 1]), isWord(bytes[start]) { continue }
                if i + 1 < bytes.count, isWord(bytes[i + 1]), isWord(bytes[i]) { continue }
                found.insert(p)
            }
        }
        return found
    }
}
