import Foundation
import PilothouseKit

/// Services the fixture tools know how to record and replay.
public enum FixtureKind: String, Codable, Sendable, CaseIterable {
    case radarr, sonarr, prowlarr, seerr, qbittorrent

    /// Default replay port for each service (the real port with a leading 1).
    public var defaultPort: UInt16 {
        switch self {
        case .radarr: 17878
        case .sonarr: 18989
        case .prowlarr: 19696
        case .seerr: 15055
        case .qbittorrent: 18080
        }
    }

    /// Offset from `--base-port` (radarr +0, sonarr +1, prowlarr +2, seerr +3, qbittorrent +4).
    public var portOffset: UInt16 { UInt16(Self.allCases.firstIndex(of: self) ?? 0) }

    public var serviceKind: ServiceKind {
        switch self {
        case .radarr: .radarr
        case .sonarr: .sonarr
        case .prowlarr: .prowlarr
        case .seerr: .seerr
        case .qbittorrent: .qbittorrent
        }
    }
}

// MARK: - Manifest

/// `Fixtures/<dataset>/manifest.json`: which services a dataset contains and where.
public struct FixtureManifest: Codable, Sendable, Hashable {
    public var name: String
    public var description: String?
    /// Reference instant every recorded date was shifted to. The server re-bases it to "now" at load
    /// time so calendars and "added 2 days ago" stay realistic forever.
    public var anchor: String?
    public var services: [FixtureServiceEntry]

    public init(name: String, description: String? = nil, anchor: String? = nil, services: [FixtureServiceEntry]) {
        self.name = name; self.description = description; self.anchor = anchor; self.services = services
    }

    public static func load(from datasetDir: URL) throws -> FixtureManifest {
        let data = try Data(contentsOf: datasetDir.appendingPathComponent("manifest.json"))
        return try JSONDecoder().decode(FixtureManifest.self, from: data)
    }
}

public struct FixtureServiceEntry: Codable, Sendable, Hashable {
    public var kind: FixtureKind
    public var port: UInt16?
    /// Directory holding `routes.json` + `bodies/`, relative to the dataset directory.
    public var dir: String?
    /// Extra latency applied to every response.
    public var delayMs: Int?
    /// Error injection rules, evaluated before any recorded route.
    public var faults: [FixtureFault]?
    /// Procedural generator evaluated before recorded routes (e.g. the `huge` dataset).
    public var generator: GeneratorSpec?

    public init(kind: FixtureKind, port: UInt16? = nil, dir: String? = nil, delayMs: Int? = nil,
                faults: [FixtureFault]? = nil, generator: GeneratorSpec? = nil) {
        self.kind = kind; self.port = port; self.dir = dir; self.delayMs = delayMs
        self.faults = faults; self.generator = generator
    }
}

public struct GeneratorSpec: Codable, Sendable, Hashable {
    public var name: String
    public var seed: UInt64?
    public var movies: Int?
    public var series: Int?
    public var torrents: Int?

    public init(name: String, seed: UInt64? = nil, movies: Int? = nil, series: Int? = nil, torrents: Int? = nil) {
        self.name = name; self.seed = seed; self.movies = movies; self.series = series; self.torrents = torrents
    }
}

/// An injected failure. `path` is a glob (`*` matches anything, including `/`).
public struct FixtureFault: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable {
        /// Respond with `status` and an error body.
        case status
        /// Respond 200 with a truncated JSON body.
        case malformed
        /// Accept the request and never answer.
        case timeout
        /// Close the connection without a response.
        case reset
    }
    public var method: String?
    public var path: String
    public var mode: Mode
    public var status: Int?

    public init(method: String? = nil, path: String = "*", mode: Mode = .status, status: Int? = nil) {
        self.method = method; self.path = path; self.mode = mode; self.status = status
    }

    /// Parses CLI / header syntax: `401`, `500`, `timeout`, `malformed`, `reset`, optionally prefixed by `<glob>=`.
    public static func parse(_ spec: String) -> FixtureFault? {
        var path = "*"
        var value = spec
        if let eq = spec.lastIndex(of: "=") {
            path = String(spec[..<eq]); value = String(spec[spec.index(after: eq)...])
        }
        switch value.lowercased() {
        case "timeout": return FixtureFault(path: path, mode: .timeout)
        case "malformed": return FixtureFault(path: path, mode: .malformed)
        case "reset": return FixtureFault(path: path, mode: .reset)
        default:
            guard let code = Int(value), (100..<600).contains(code) else { return nil }
            return FixtureFault(path: path, mode: .status, status: code)
        }
    }

    func matches(method m: String, path p: String) -> Bool {
        if let method, method != "*", method.uppercased() != m.uppercased() { return false }
        return Glob.match(path, p)
    }
}

enum Glob {
    static func match(_ pattern: String, _ s: String) -> Bool {
        if pattern == "*" { return true }
        let p = Array(pattern), t = Array(s)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == t[ti] || p[pi] == "?" { pi += 1; ti += 1 }
            else if pi < p.count, p[pi] == "*" { star = pi; mark = ti; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; ti = mark }
            else { return false }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}

// MARK: - Routes

/// `routes.json` inside a service directory.
public struct RouteFile: Codable, Sendable {
    public var kind: FixtureKind
    public var routes: [Route]

    public init(kind: FixtureKind, routes: [Route]) { self.kind = kind; self.routes = routes }
}

/// One recorded response.
public struct Route: Codable, Sendable, Hashable {
    public var method: String
    public var path: String
    /// Normalized query (see `QueryNormalizer`), or `*` to match any query on this path.
    public var query: String
    public var status: Int
    public var contentType: String
    /// File name inside `bodies/`.
    public var body: String

    public init(method: String = "GET", path: String, query: String = "", status: Int = 200,
                contentType: String = "application/json", body: String) {
        self.method = method; self.path = path; self.query = query; self.status = status
        self.contentType = contentType; self.body = body
    }
}

/// Canonical form of a query string for matching.
public enum QueryNormalizer {
    /// Authentication parameters are never part of a match.
    public static let authKeys: Set<String> = ["apikey", "api_key", "x-api-key", "x-plex-token", "token", "access_token"]

    /// Parameters that select a time window, a page or a sort order. When no exact match exists the
    /// server retries without them, so a client asking for page 2 or another date range still gets data.
    public static let volatileKeys: Set<String> = [
        "start", "end", "page", "pagesize", "take", "skip", "sort", "sortkey", "sortdirection", "last_known_id",
        "unmonitored", "limit", "offset", "language", "_", "includeepisodefile", "includeepisodeimages"
    ]

    public static func parse(_ raw: String) -> [(String, String)] {
        raw.split(separator: "&", omittingEmptySubsequences: true).map { part in
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
            let v = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])) : ""
            return (k, v)
        }
    }

    public static func normalize(_ items: [(String, String)], dropping extra: Set<String> = []) -> String {
        items
            .filter { !authKeys.contains($0.0.lowercased()) && !extra.contains($0.0.lowercased()) }
            .sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
            .map { "\(encode($0.0))=\(encode($0.1))" }
            .joined(separator: "&")
    }

    public static func normalize(_ raw: String) -> String { normalize(parse(raw)) }

    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~:")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

// MARK: - JSON helpers

public enum FixtureJSON {
    /// Stable, diff-friendly encoding used for every committed body.
    public static func encode(_ value: JSONValue, pretty: Bool = true) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(value)) ?? Data("null".utf8)
    }

    public static func decode(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}

/// Small deterministic PRNG (SplitMix64) so generated data is identical on every machine.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// 40 lowercase hex characters derived from `seed` + `index`, shaped like a BitTorrent info hash.
    public static func hash40(_ seed: UInt64, _ index: Int) -> String {
        var r = SeededRandom(seed: seed &+ UInt64(index) &* 0x100000001B3)
        var s = ""
        while s.count < 40 { s += String(format: "%016llx", r.next()) }
        return String(s.prefix(40))
    }
}
