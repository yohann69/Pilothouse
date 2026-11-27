import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Jackett

public struct JackettIndexer: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var type: String?          // public | private | semi-private
    public var configured: Bool
    public var lastError: String?
}

public struct JackettResult: Sendable, Hashable, Identifiable {
    public var title: String
    public var tracker: String
    public var category: String?
    public var size: Int64
    public var seeders: Int
    public var peers: Int
    public var link: String?
    public var magnet: String?
    public var details: String?
    public var published: Date?
    public var id: String { (link ?? magnet ?? title) + tracker }
    public var downloadURL: String? { magnet ?? link }
}

/// Jackett: configured indexers and a search across all of them.
public final class JackettClient: Sendable {
    public let http: HTTPClient
    public init(config: ServiceConfig) { http = HTTPClient(config: config, ephemeralCookies: true) }
    private var key: (String, String) { ("apikey", http.config.apiKey) }

    /// The indexer list is served to the web UI's session: open it (with the admin password when one is set).
    private func session() async throws {
        if http.config.password.isEmpty {
            _ = try await http.send(.get, "/UI/Dashboard", acceptStatus: { _ in true })
        } else {
            _ = try await http.send(.post, "/UI/Dashboard", body: .form([("password", http.config.password)]), acceptStatus: { _ in true })
        }
    }

    public func version() async throws -> String {
        // Torznab capabilities answer with the server version in the XML header; the JSON server config needs a session.
        let (data, resp) = try await http.send(.get, "/api/v2.0/indexers/all/results/torznab/api", query: [key, ("t", "caps")])
        guard resp.statusCode == 200, String(decoding: data, as: UTF8.self).contains("<caps") else { throw APIError.decoding("Jackett caps") }
        if let v = try? await http.decode(JSONValue.self, .get, "/api/v2.0/server/config", query: [key]), let s = v["app_version"]?.stringValue { return s }
        return "Jackett"
    }

    public func indexers() async throws -> [JackettIndexer] {
        try await session()
        let list = try await http.decode([JSONValue].self, .get, "/api/v2.0/indexers", query: [key, ("configured", "true")])
        return list.map { j in
            JackettIndexer(id: j["id"]?.stringValue ?? "", name: j["name"]?.stringValue ?? "", type: j["type"]?.stringValue,
                           configured: j["configured"]?.boolValue ?? true, lastError: j["last_error"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    public func search(_ query: String, indexer: String = "all") async throws -> (results: [JackettResult], failed: [String]) {
        let j = try await http.decode(JSONValue.self, .get, "/api/v2.0/indexers/\(indexer)/results", query: [key, ("Query", query)])
        let iso = ISO8601DateFormatter()
        let results = (j["Results"]?.arrayValue ?? []).map { r in
            JackettResult(title: r["Title"]?.stringValue ?? "", tracker: r["Tracker"]?.stringValue ?? "", category: r["CategoryDesc"]?.stringValue,
                          size: Int64(r["Size"]?.doubleValue ?? 0), seeders: r["Seeders"]?.intValue ?? 0, peers: r["Peers"]?.intValue ?? 0,
                          link: r["Link"]?.stringValue, magnet: r["MagnetUri"]?.stringValue, details: r["Details"]?.stringValue,
                          published: r["PublishDate"]?.stringValue.flatMap { iso.date(from: $0) })
        }
        let failed = (j["Indexers"]?.arrayValue ?? []).filter { $0["Status"]?.intValue == 1 || $0["Error"]?.stringValue?.isEmpty == false }
            .compactMap { $0["Name"]?.stringValue }
        return (results.sorted { $0.seeders > $1.seeders }, failed)
    }
}

// MARK: - Ombi

public struct OmbiRequest: Sendable, Hashable, Identifiable {
    public var id: Int
    public var isMovie: Bool
    public var title: String
    public var year: String?
    public var posterPath: String?
    public var requestedBy: String?
    public var requestedDate: Date?
    public var approved: Bool
    public var denied: Bool
    public var available: Bool
    public var status: String {
        available ? "Available" : denied ? "Denied" : approved ? "Approved" : "Pending"
    }
}

/// Ombi: movie and TV requests, approve and deny.
public final class OmbiClient: Sendable {
    public let http: HTTPClient
    public init(config: ServiceConfig) { http = HTTPClient(config: config, authHeaders: ["ApiKey": config.apiKey]) }

    public func version() async throws -> String {
        let j = try await http.decode(JSONValue.self, .get, "/api/v1/Settings/about")
        return j["version"]?.stringValue ?? "Ombi"
    }

    public func requests() async throws -> [OmbiRequest] {
        async let m = http.decode([JSONValue].self, .get, "/api/v1/Request/movie")
        async let t = http.decode([JSONValue].self, .get, "/api/v1/Request/tvlite")
        let (movies, shows) = try await (m, t)
        let iso = ISO8601DateFormatter()
        func date(_ v: JSONValue?) -> Date? {
            guard let s = v?.stringValue else { return nil }
            return iso.date(from: s) ?? iso.date(from: s + "Z")
        }
        let mm = movies.map { j in
            OmbiRequest(id: j["id"]?.intValue ?? 0, isMovie: true, title: j["title"]?.stringValue ?? "", year: j["releaseDate"]?.stringValue.map { String($0.prefix(4)) },
                        posterPath: j["posterPath"]?.stringValue, requestedBy: j["requestedUser"]?["userName"]?.stringValue, requestedDate: date(j["requestedDate"]),
                        approved: j["approved"]?.boolValue ?? false, denied: j["denied"]?.boolValue ?? false, available: j["available"]?.boolValue ?? false)
        }
        let tt = shows.map { j in
            let child = j["childRequests"]?.arrayValue?.first
            return OmbiRequest(id: child?["id"]?.intValue ?? j["id"]?.intValue ?? 0, isMovie: false, title: j["title"]?.stringValue ?? "",
                               year: j["releaseDate"]?.stringValue.map { String($0.prefix(4)) }, posterPath: j["posterPath"]?.stringValue,
                               requestedBy: child?["requestedUser"]?["userName"]?.stringValue, requestedDate: date(child?["requestedDate"]),
                               approved: child?["approved"]?.boolValue ?? false, denied: child?["denied"]?.boolValue ?? false,
                               available: child?["available"]?.boolValue ?? false)
        }
        return (mm + tt).sorted { ($0.requestedDate ?? .distantPast) > ($1.requestedDate ?? .distantPast) }
    }

    public func approve(_ r: OmbiRequest) async throws {
        _ = try await http.send(.post, r.isMovie ? "/api/v1/Request/movie/approve" : "/api/v1/Request/tv/approve",
                                body: try .encode(JSONValue.object(["id": JSONValue(r.id)])))
    }
    public func deny(_ r: OmbiRequest, reason: String = "") async throws {
        _ = try await http.send(.put, r.isMovie ? "/api/v1/Request/movie/deny" : "/api/v1/Request/tv/deny",
                                body: try .encode(JSONValue.object(["id": JSONValue(r.id), "reason": .string(reason)])))
    }
}

// MARK: - Tautulli

public struct TautulliSession: Sendable, Hashable, Identifiable {
    public var id: String
    public var user: String
    public var title: String
    public var subtitle: String?
    public var progress: Double
    public var state: String
    public var decision: String          // direct play | copy | transcode
    public var player: String?
    public var quality: String?
    public var thumb: String?
}

public struct TautulliHistoryItem: Sendable, Hashable, Identifiable {
    public var id: String
    public var user: String
    public var title: String
    public var date: Date?
    public var duration: Int             // seconds watched
    public var percent: Int
    public var player: String?
}

public struct TautulliStat: Sendable, Hashable, Identifiable {
    public var id: String { title + "\(count)" }
    public var title: String
    public var count: Int
    public var detail: String?
    public var thumb: String?
}

/// Tautulli: what's playing now, play history and the most watched titles and users.
public final class TautulliClient: Sendable {
    public let http: HTTPClient
    public init(config: ServiceConfig) { http = HTTPClient(config: config) }

    private func cmd(_ name: String, _ extra: [(String, String)] = []) async throws -> JSONValue {
        let j = try await http.decode(JSONValue.self, .get, "/api/v2", query: [("apikey", http.config.apiKey), ("cmd", name)] + extra)
        guard j["response"]?["result"]?.stringValue == "success" else {
            throw APIError.http(status: 200, message: j["response"]?["message"]?.stringValue ?? "Tautulli error")
        }
        return j["response"]?["data"] ?? .null
    }

    public func version() async throws -> String { try await cmd("get_tautulli_info")["tautulli_version"]?.stringValue ?? "" }

    public func activity() async throws -> [TautulliSession] {
        (try await cmd("get_activity")["sessions"]?.arrayValue ?? []).map { s in
            let isEpisode = s["media_type"]?.stringValue == "episode"
            return TautulliSession(id: s["session_key"]?.stringValue ?? UUID().uuidString, user: s["friendly_name"]?.stringValue ?? s["user"]?.stringValue ?? "",
                                   title: isEpisode ? (s["grandparent_title"]?.stringValue ?? "") : (s["title"]?.stringValue ?? ""),
                                   subtitle: isEpisode ? "S\(s["parent_media_index"]?.stringValue ?? "")·E\(s["media_index"]?.stringValue ?? "") · \(s["title"]?.stringValue ?? "")" : s["year"]?.stringValue,
                                   progress: (Double(s["progress_percent"]?.stringValue ?? "0") ?? 0) / 100, state: s["state"]?.stringValue ?? "",
                                   decision: s["transcode_decision"]?.stringValue ?? "", player: s["player"]?.stringValue,
                                   quality: s["quality_profile"]?.stringValue, thumb: s["thumb"]?.stringValue)
        }
    }

    public func history(length: Int = 50) async throws -> [TautulliHistoryItem] {
        (try await cmd("get_history", [("length", "\(length)")])["data"]?.arrayValue ?? []).map { h in
            TautulliHistoryItem(id: h["id"]?.stringValue ?? h["reference_id"]?.stringValue ?? UUID().uuidString,
                                user: h["friendly_name"]?.stringValue ?? "", title: h["full_title"]?.stringValue ?? "",
                                date: h["date"]?.doubleValue.map { Date(timeIntervalSince1970: $0) }, duration: h["play_duration"]?.intValue ?? h["duration"]?.intValue ?? 0,
                                percent: h["percent_complete"]?.intValue ?? 0, player: h["player"]?.stringValue)
        }
    }

    /// Top movies, top shows, top users… for the last `days` days.
    public func homeStats(days: Int = 30) async throws -> [String: [TautulliStat]] {
        var out: [String: [TautulliStat]] = [:]
        for block in try await cmd("get_home_stats", [("time_range", "\(days)"), ("stats_count", "10")]).arrayValue ?? [] {
            guard let id = block["stat_id"]?.stringValue else { continue }
            out[id] = (block["rows"]?.arrayValue ?? []).map { r in
                TautulliStat(title: r["title"]?.stringValue ?? r["friendly_name"]?.stringValue ?? r["user"]?.stringValue ?? "",
                             count: r["total_plays"]?.intValue ?? r["users_watched"]?.intValue ?? r["count"]?.intValue ?? 0,
                             detail: r["year"]?.stringValue, thumb: r["thumb"]?.stringValue)
            }
        }
        return out
    }
}
