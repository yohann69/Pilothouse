import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PilothouseKit

/// A GET request the recorder issues. Mirrors what the PilothouseKit clients send.
public struct RecordedEndpoint: Sendable, Hashable {
    public var path: String
    public var query: [String: String]
    public var orderedQuery: [(String, String)] { query.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }

    public init(_ path: String, _ query: [(String, String)] = []) {
        self.path = path
        self.query = Dictionary(query, uniquingKeysWith: { a, _ in a })
    }
}

/// The read-only endpoints recorded for each service. Add an entry here when a client gains a new GET.
public enum EndpointCatalog {
    static func arrSystem(_ v: String, log: Bool = true) -> [RecordedEndpoint] {
        var e = [
            RecordedEndpoint("/api/\(v)/system/status"), RecordedEndpoint("/api/\(v)/health"),
            RecordedEndpoint("/api/\(v)/system/task"), RecordedEndpoint("/api/\(v)/tag"),
            RecordedEndpoint("/api/\(v)/command")
        ]
        if log {
            e.append(RecordedEndpoint("/api/\(v)/log", [("page", "1"), ("pageSize", "100"), ("sortKey", "time"), ("sortDirection", "descending")]))
        }
        return e
    }

    static func arrLibrary(_ v: String) -> [RecordedEndpoint] {
        [RecordedEndpoint("/api/\(v)/diskspace"), RecordedEndpoint("/api/\(v)/qualityprofile"),
         RecordedEndpoint("/api/\(v)/rootfolder"), RecordedEndpoint("/api/\(v)/queue/status"),
         RecordedEndpoint("/api/\(v)/blocklist", [("page", "1"), ("pageSize", "50"), ("sortKey", "date"), ("sortDirection", "descending")])]
    }

    static func iso(_ d: Date) -> String { d.formatted(.iso8601) }

    /// Static endpoints (per-item endpoints are discovered from list responses, see `Recorder`).
    public static func endpoints(for kind: FixtureKind, now: Date = Date()) -> [RecordedEndpoint] {
        let start = iso(now.addingTimeInterval(-30 * 86_400)), end = iso(now.addingTimeInterval(90 * 86_400))
        switch kind {
        case .radarr:
            return arrSystem("v3") + arrLibrary("v3") + [
                RecordedEndpoint("/api/v3/movie"),
                RecordedEndpoint("/api/v3/queue", [("page", "1"), ("pageSize", "200"), ("includeMovie", "true"), ("includeUnknownMovieItems", "true")]),
                RecordedEndpoint("/api/v3/history", [("page", "1"), ("pageSize", "50"), ("sortKey", "date"), ("sortDirection", "descending"), ("includeMovie", "true")]),
                RecordedEndpoint("/api/v3/calendar", [("start", start), ("end", end), ("unmonitored", "true")]),
                RecordedEndpoint("/api/v3/wanted/missing", [("page", "1"), ("pageSize", "50"), ("sortKey", "movieMetadata.sortTitle"), ("sortDirection", "ascending"), ("monitored", "true")]),
                RecordedEndpoint("/api/v3/wanted/cutoff", [("page", "1"), ("pageSize", "50"), ("sortKey", "movieMetadata.sortTitle"), ("sortDirection", "ascending"), ("monitored", "true")])
            ]
        case .sonarr:
            return arrSystem("v3") + arrLibrary("v3") + [
                RecordedEndpoint("/api/v3/series"),
                RecordedEndpoint("/api/v3/queue", [("page", "1"), ("pageSize", "200"), ("includeSeries", "true"), ("includeEpisode", "true"), ("includeUnknownSeriesItems", "true")]),
                RecordedEndpoint("/api/v3/history", [("page", "1"), ("pageSize", "50"), ("sortKey", "date"), ("sortDirection", "descending"), ("includeSeries", "true"), ("includeEpisode", "true")]),
                RecordedEndpoint("/api/v3/calendar", [("start", start), ("end", end), ("unmonitored", "true"), ("includeSeries", "true"), ("includeEpisodeFile", "false"), ("includeEpisodeImages", "false")]),
                RecordedEndpoint("/api/v3/wanted/missing", [("page", "1"), ("pageSize", "50"), ("sortKey", "episodes.airDateUtc"), ("sortDirection", "descending"), ("includeSeries", "true"), ("monitored", "true")]),
                RecordedEndpoint("/api/v3/wanted/cutoff", [("page", "1"), ("pageSize", "50"), ("sortKey", "episodes.airDateUtc"), ("sortDirection", "descending"), ("includeSeries", "true"), ("monitored", "true")])
            ]
        case .prowlarr:
            return arrSystem("v1") + [
                RecordedEndpoint("/api/v1/indexer"), RecordedEndpoint("/api/v1/indexerstats"),
                RecordedEndpoint("/api/v1/indexerstatus"), RecordedEndpoint("/api/v1/applications"),
                RecordedEndpoint("/api/v1/downloadclient"),
                RecordedEndpoint("/api/v1/history", [("page", "1"), ("pageSize", "50"), ("sortKey", "date"), ("sortDirection", "descending")])
            ]
        case .seerr:
            var e = [RecordedEndpoint("/api/v1/status"), RecordedEndpoint("/api/v1/auth/me"),
                     RecordedEndpoint("/api/v1/request/count"), RecordedEndpoint("/api/v1/service/radarr"),
                     RecordedEndpoint("/api/v1/service/sonarr"),
                     RecordedEndpoint("/api/v1/search", [("query", "the"), ("page", "1"), ("language", "en")])]
            for p in ["discover/trending", "discover/movies", "discover/movies/upcoming", "discover/tv", "discover/tv/upcoming"] {
                e.append(RecordedEndpoint("/api/v1/" + p, [("page", "1"), ("language", "en")]))
            }
            for f in SeerrRequestFilter.allCases where f != .all {
                e.append(RecordedEndpoint("/api/v1/request", [("take", "30"), ("skip", "0"), ("filter", f.rawValue), ("sort", "added")]))
            }
            for f in ["open", "resolved", "all"] {
                e.append(RecordedEndpoint("/api/v1/issue", [("take", "30"), ("skip", "0"), ("filter", f), ("sort", "added")]))
            }
            return e
        case .qbittorrent:
            return [RecordedEndpoint("/api/v2/app/version"), RecordedEndpoint("/api/v2/app/webapiVersion"),
                    RecordedEndpoint("/api/v2/sync/maindata", [("rid", "0")]), RecordedEndpoint("/api/v2/transfer/speedLimitsMode"),
                    RecordedEndpoint("/api/v2/app/preferences"), RecordedEndpoint("/api/v2/app/defaultSavePath"),
                    RecordedEndpoint("/api/v2/log/main", [("last_known_id", "-1")])]
        }
    }
}

/// Records raw (NOT anonymized) responses from a live server into a service directory.
/// Raw recordings contain secrets: keep them outside the repository and delete them after anonymizing.
public final class Recorder: Sendable {
    public let kind: FixtureKind
    public let config: ServiceConfig
    let http: HTTPClient
    /// How many torrents get per-torrent detail recordings (properties, files, trackers, peers).
    public let torrentDetails: Int
    let log: @Sendable (String) -> Void

    public init(kind: FixtureKind, config: ServiceConfig, torrentDetails: Int = 25, log: @escaping @Sendable (String) -> Void = { print($0) }) {
        self.kind = kind
        self.config = config
        self.torrentDetails = torrentDetails
        self.log = log
        let auth: [String: String] = kind == .qbittorrent ? [:] : ["X-Api-Key": config.apiKey]
        http = HTTPClient(config: config, authHeaders: auth, ephemeralCookies: kind == .qbittorrent)
    }

    public struct Recording: Sendable {
        public var kind: FixtureKind
        public var routes: [(Route, Data)]
    }

    public func record(now: Date = Date()) async throws -> Recording {
        var out: [(Route, Data)] = []
        var seen = Set<String>()
        if kind == .qbittorrent, !config.username.isEmpty {
            let base = http.baseURL?.absoluteString ?? ""
            _ = try await http.send(.post, "/api/v2/auth/login", body: .form([("username", config.username), ("password", config.password)]),
                                    headers: ["Referer": base, "Origin": base], acceptStatus: { _ in true })
        }
        func fetch(_ e: RecordedEndpoint) async -> Data? {
            let key = e.path + "?" + QueryNormalizer.normalize(e.orderedQuery)
            guard seen.insert(key).inserted else { return nil }
            do {
                let (data, resp) = try await http.send(.get, e.path, query: e.orderedQuery, acceptStatus: { _ in true })
                let type = (resp.value(forHTTPHeaderField: "Content-Type") ?? "application/json").components(separatedBy: ";")[0]
                guard (200..<300).contains(resp.statusCode) else {
                    log("  skip \(e.path) → HTTP \(resp.statusCode)")
                    return nil
                }
                out.append((Route(path: e.path, query: QueryNormalizer.normalize(e.orderedQuery), status: resp.statusCode,
                                  contentType: type, body: ""), data))
                log("  \(e.path) \(data.count) B")
                return data
            } catch {
                log("  fail \(e.path): \(error.localizedDescription)")
                return nil
            }
        }

        var bodies: [String: JSONValue] = [:]
        for e in EndpointCatalog.endpoints(for: kind, now: now) {
            if let d = await fetch(e), let v = FixtureJSON.decode(d) { bodies[e.path + "?" + QueryNormalizer.normalize(e.orderedQuery)] = v }
        }
        func body(_ path: String) -> JSONValue? { bodies.first { $0.key.hasPrefix(path + "?") }?.value }

        switch kind {
        case .radarr:
            for m in body("/api/v3/movie")?.arrayValue ?? [] {
                guard let id = m["id"]?.intValue else { continue }
                if m["hasFile"]?.boolValue == true { _ = await fetch(RecordedEndpoint("/api/v3/moviefile", [("movieId", "\(id)")])) }
                _ = await fetch(RecordedEndpoint("/api/v3/history/movie", [("movieId", "\(id)")]))
            }
        case .sonarr:
            for s in body("/api/v3/series")?.arrayValue ?? [] {
                guard let id = s["id"]?.intValue else { continue }
                _ = await fetch(RecordedEndpoint("/api/v3/episode", [("seriesId", "\(id)")]))
                _ = await fetch(RecordedEndpoint("/api/v3/episodefile", [("seriesId", "\(id)")]))
                _ = await fetch(RecordedEndpoint("/api/v3/history/series", [("seriesId", "\(id)"), ("includeEpisode", "true")]))
            }
        case .seerr:
            // Every page of the full request list, then the media details those requests point to.
            var requests: [JSONValue] = body("/api/v1/request")?["results"]?.arrayValue ?? []
            let first = await fetch(RecordedEndpoint("/api/v1/request", [("take", "30"), ("skip", "0"), ("filter", "all"), ("sort", "added")]))
            let firstPage = first.flatMap(FixtureJSON.decode)
            requests += firstPage?["results"]?.arrayValue ?? []
            let pages = firstPage?["pageInfo"]?["pages"]?.intValue ?? 1
            if pages > 1 {
                for p in 1..<pages {
                    let d = await fetch(RecordedEndpoint("/api/v1/request", [("take", "30"), ("skip", "\(p * 30)"), ("filter", "all"), ("sort", "added")]))
                    requests += d.flatMap(FixtureJSON.decode)?["results"]?.arrayValue ?? []
                }
            }
            var media = Set<String>()
            for r in requests {
                guard let m = r["media"], let tmdb = m["tmdbId"]?.intValue else { continue }
                media.insert("\(m["mediaType"]?.stringValue == "tv" ? "tv" : "movie")/\(tmdb)")
            }
            for m in media.sorted() { _ = await fetch(RecordedEndpoint("/api/v1/" + m)) }
            for svc in ["radarr", "sonarr"] {
                for s in body("/api/v1/service/\(svc)")?.arrayValue ?? [] {
                    if let id = s["id"]?.intValue { _ = await fetch(RecordedEndpoint("/api/v1/service/\(svc)/\(id)")) }
                }
            }
        case .qbittorrent:
            let torrents = body("/api/v2/sync/maindata")?["torrents"]?.objectValue ?? [:]
            let recent = torrents.sorted { ($0.value["added_on"]?.doubleValue ?? 0) > ($1.value["added_on"]?.doubleValue ?? 0) }
            for (hash, _) in recent.prefix(torrentDetails) {
                for p in ["properties", "files", "trackers", "webseeds"] {
                    _ = await fetch(RecordedEndpoint("/api/v2/torrents/" + p, [("hash", hash)]))
                }
                _ = await fetch(RecordedEndpoint("/api/v2/sync/torrentPeers", [("hash", hash), ("rid", "0")]))
            }
        case .prowlarr:
            break
        }
        return Recording(kind: kind, routes: out)
    }

    /// Public TMDB details for every catalog title, fetched through Seerr. The anonymizer builds Seerr
    /// media pages, discover rows and search results from these so artwork and credits are real.
    public func recordCatalogDetails() async -> Recording {
        var out: [(Route, Data)] = []
        let paths = SyntheticCatalog.movies.map { "/api/v1/movie/\($0.tmdbId)" } + SyntheticCatalog.series.map { "/api/v1/tv/\($0.tmdbId)" }
        for p in paths {
            guard let (data, resp) = try? await http.send(.get, p, acceptStatus: { _ in true }), resp.statusCode == 200 else {
                log("  catalog miss \(p)"); continue
            }
            out.append((Route(path: p, body: ""), data))
        }
        log("  catalog details: \(out.count)")
        return Recording(kind: .seerr, routes: out)
    }
}

// MARK: - Writing service directories

public enum FixtureWriter {
    /// Writes `routes.json` + `bodies/` (bodies get stable, readable file names).
    public static func write(kind: FixtureKind, routes: [(Route, Data)], to dir: URL, pretty: Bool = true) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        let bodies = dir.appendingPathComponent("bodies")
        try fm.createDirectory(at: bodies, withIntermediateDirectories: true)
        var used = Set<String>()
        var list: [Route] = []
        for (r, data) in routes.sorted(by: { ($0.0.path, $0.0.query) < ($1.0.path, $1.0.query) }) {
            var route = r
            let isJSON = route.contentType.contains("json")
            let base = fileName(route)
            var name = base + (isJSON ? ".json" : ".txt")
            var n = 2
            while used.contains(name) { name = "\(base)-\(n)" + (isJSON ? ".json" : ".txt"); n += 1 }
            used.insert(name)
            route.body = name
            var out = data
            if isJSON, let v = FixtureJSON.decode(data) { out = FixtureJSON.encode(v, pretty: pretty) }
            try out.write(to: bodies.appendingPathComponent(name))
            list.append(route)
        }
        let file = RouteFile(kind: kind, routes: list)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(file).write(to: dir.appendingPathComponent("routes.json"))
    }

    static func fileName(_ r: Route) -> String {
        var s = r.path.replacingOccurrences(of: "/api/", with: "")
        if !r.query.isEmpty {
            let q = r.query == "*" ? "any" : QueryNormalizer.parse(r.query)
                .filter { !QueryNormalizer.volatileKeys.contains($0.0.lowercased()) && $0.0 != "includeMovie" && !$0.0.hasPrefix("include") }
                .map { "\($0.0)-\($0.1)" }.joined(separator: "_")
            if !q.isEmpty { s += "__" + q }
        }
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let cleaned = String(s.map { allowed.contains($0) ? $0 : "_" })
        return r.method == "GET" ? String(cleaned.prefix(120)) : r.method.lowercased() + "_" + String(cleaned.prefix(110))
    }

    public static func readRoutes(from dir: URL) throws -> (FixtureKind, [(Route, Data)]) {
        let file = try JSONDecoder().decode(RouteFile.self, from: Data(contentsOf: dir.appendingPathComponent("routes.json")))
        let bodies = dir.appendingPathComponent("bodies")
        return (file.kind, try file.routes.map { ($0, try Data(contentsOf: bodies.appendingPathComponent($0.body))) })
    }
}
