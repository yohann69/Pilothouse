import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct BazarrLanguage: Sendable, Hashable, Identifiable {
    public var code2: String
    public var name: String
    public var forced: Bool
    public var hearingImpaired: Bool
    public var path: String?
    public var id: String { "\(code2)|\(forced)|\(hearingImpaired)|\(path ?? "")" }
    public var label: String { name + (forced ? " (forced)" : "") + (hearingImpaired ? " (SDH)" : "") }

    init(_ j: JSONValue) {
        code2 = j["code2"]?.stringValue ?? ""
        name = j["name"]?.stringValue ?? code2
        forced = j["forced"]?.boolValue ?? false
        hearingImpaired = j["hi"]?.boolValue ?? false
        path = j["path"]?.stringValue
    }
}

/// A movie or an episode as Bazarr sees it: which subtitles exist and which are missing.
public struct BazarrItem: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable { case movie, episode }
    public var kind: Kind
    public var arrID: Int                   // radarrId or sonarrEpisodeId
    public var seriesID: Int?               // sonarrSeriesId
    public var title: String
    public var subtitle: String?            // episode "S01E02 · Title"
    public var subtitles: [BazarrLanguage]
    public var missing: [BazarrLanguage]
    public var audioLanguage: String?
    public var id: String { "\(kind.rawValue)\(arrID)" }

    init(_ j: JSONValue, kind: Kind) {
        self.kind = kind
        if kind == .movie {
            arrID = j["radarrId"]?.intValue ?? 0
            title = j["title"]?.stringValue ?? ""
        } else {
            arrID = j["sonarrEpisodeId"]?.intValue ?? 0
            seriesID = j["sonarrSeriesId"]?.intValue
            title = j["seriesTitle"]?.stringValue ?? j["title"]?.stringValue ?? ""
            let ep = j["episode_number"]?.stringValue ?? j["episode"]?.stringValue
            subtitle = [ep, j["episodeTitle"]?.stringValue ?? (j["seriesTitle"] != nil ? j["title"]?.stringValue : nil)].compactMap { $0 }.joined(separator: " · ")
        }
        subtitles = (j["subtitles"]?.arrayValue ?? []).map(BazarrLanguage.init).filter { $0.path != nil || !$0.code2.isEmpty }
        missing = (j["missing_subtitles"]?.arrayValue ?? []).map(BazarrLanguage.init)
        audioLanguage = j["audio_language"]?.arrayValue?.first?["name"]?.stringValue
    }
}

/// One subtitle a provider offers in a manual search.
public struct BazarrCandidate: Sendable, Hashable, Identifiable {
    public var provider: String
    public var release: [String]
    public var score: Int
    public var language: String
    public var hearingImpaired: Bool
    public var forced: Bool
    public var uploader: String?
    public var url: String?
    public var matches: [String]
    public var dontMatches: [String]
    /// Opaque payload Bazarr needs back to download this exact subtitle.
    public var subtitleToken: String
    public var originalFormat: Bool
    public var id: String { provider + subtitleToken.prefix(40) }

    init(_ j: JSONValue) {
        provider = j["provider"]?.stringValue ?? ""
        release = j["release_info"]?.arrayValue?.compactMap(\.stringValue) ?? []
        score = j["score"]?.intValue ?? Int(j["score"]?.doubleValue ?? 0)
        language = j["language"]?.stringValue ?? ""
        hearingImpaired = (j["hearing_impaired"]?.stringValue ?? "") == "True" || j["hearing_impaired"]?.boolValue == true
        forced = (j["forced"]?.stringValue ?? "") == "True" || j["forced"]?.boolValue == true
        uploader = j["uploader"]?.stringValue
        url = j["url"]?.stringValue
        matches = j["matches"]?.arrayValue?.compactMap(\.stringValue) ?? []
        dontMatches = j["dont_matches"]?.arrayValue?.compactMap(\.stringValue) ?? []
        subtitleToken = j["subtitle"]?.stringValue ?? ""
        originalFormat = (j["original_format"]?.stringValue ?? "") == "True" || j["original_format"]?.boolValue == true
    }
}

public struct BazarrHistoryEntry: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var action: String
    public var language: String?
    public var provider: String?
    public var score: String?
    public var date: String?
}

public struct BazarrLanguageChoice: Sendable, Hashable, Identifiable {
    public var code2: String
    public var name: String
    public var id: String { code2 }
    public init(code2: String, name: String) { self.code2 = code2; self.name = name }
}

/// A series as Bazarr lists it, with how many of its episodes still miss a wanted subtitle.
public struct BazarrSeries: Sendable, Hashable, Identifiable {
    public var id: Int                      // sonarrSeriesId
    public var title: String
    public var year: String?
    public var episodeFileCount: Int
    public var episodeMissingCount: Int
    public var profileID: Int?

    init(_ j: JSONValue) {
        id = j["sonarrSeriesId"]?.intValue ?? 0
        title = j["title"]?.stringValue ?? ""
        year = j["year"]?.stringValue ?? j["year"]?.intValue.map(String.init)
        episodeFileCount = j["episodeFileCount"]?.intValue ?? 0
        episodeMissingCount = j["episodeMissingCount"]?.intValue ?? 0
        profileID = j["profileId"]?.intValue
    }
}

/// A subtitle provider Bazarr has throttled (errors, rate limits, bad credentials) and when it retries.
public struct BazarrProvider: Sendable, Hashable, Identifiable {
    public var name: String
    public var status: String
    public var retry: String?
    public var id: String { name }
    public var isThrottled: Bool { !status.isEmpty && status.lowercased() != "good" }

    init(_ j: JSONValue) {
        name = j["name"]?.stringValue ?? ""
        status = j["status"]?.stringValue ?? ""
        retry = j["retry"]?.stringValue
    }
}

/// A subtitle Bazarr won't download again for a movie or an episode.
public struct BazarrBlacklistEntry: Sendable, Hashable, Identifiable {
    public var kind: BazarrItem.Kind
    public var title: String
    public var subtitle: String?
    public var provider: String
    public var subsID: String
    public var language: String?
    public var date: String?
    public var id: String { "\(kind.rawValue)|\(provider)|\(subsID)" }

    init(_ j: JSONValue, kind: BazarrItem.Kind) {
        self.kind = kind
        if kind == .movie {
            title = j["title"]?.stringValue ?? ""
        } else {
            title = j["seriesTitle"]?.stringValue ?? ""
            subtitle = [j["episode_number"]?.stringValue, j["episodeTitle"]?.stringValue].compactMap { $0 }.joined(separator: " · ")
        }
        provider = j["provider"]?.stringValue ?? ""
        subsID = j["subs_id"]?.stringValue ?? ""
        language = j["language"]?["name"]?.stringValue
        date = j["parsed_timestamp"]?.stringValue ?? j["timestamp"]?.stringValue
    }
}

/// Bazarr: subtitles for movies and episodes — wanted lists, manual provider search and download,
/// automatic search, timing sync, history and language profiles.
public final class BazarrClient: Sendable {
    public let http: HTTPClient

    public init(config: ServiceConfig) {
        http = HTTPClient(config: config, authHeaders: ["X-API-KEY": config.apiKey])
    }

    private func json(_ path: String, query: [(String, String)] = []) async throws -> JSONValue {
        try await http.decode(JSONValue.self, .get, "/api/" + path, query: query)
    }
    @discardableResult
    private func send(_ m: HTTPMethod, _ path: String, query: [(String, String)] = [], form: [(String, String)]? = nil) async throws -> Data {
        try await http.send(m, "/api/" + path, query: query, body: form.map { .form($0) } ?? .none).0
    }

    public func version() async throws -> String {
        try await json("system/status")["data"]?["bazarr_version"]?.stringValue ?? ""
    }

    public func movies() async throws -> [BazarrItem] {
        (try await json("movies", query: [("start", "0"), ("length", "-1")])["data"]?.arrayValue ?? []).map { BazarrItem($0, kind: .movie) }
    }
    public func movie(radarrID: Int) async throws -> BazarrItem? {
        (try await json("movies", query: [("radarrid[]", "\(radarrID)")])["data"]?.arrayValue ?? []).first.map { BazarrItem($0, kind: .movie) }
    }
    public func episodes(seriesID: Int) async throws -> [BazarrItem] {
        (try await json("episodes", query: [("seriesid[]", "\(seriesID)")])["data"]?.arrayValue ?? []).map { BazarrItem($0, kind: .episode) }
    }

    public func wanted(_ kind: BazarrItem.Kind, length: Int = 100) async throws -> (items: [BazarrItem], total: Int) {
        let j = try await json(kind == .movie ? "movies/wanted" : "episodes/wanted", query: [("start", "0"), ("length", "\(length)")])
        return ((j["data"]?.arrayValue ?? []).map { BazarrItem($0, kind: kind) }, j["total"]?.intValue ?? 0)
    }

    /// Manual search across all enabled providers (slow: providers are queried live).
    public func candidates(for item: BazarrItem) async throws -> [BazarrCandidate] {
        let j = item.kind == .movie
            ? try await json("providers/movies", query: [("radarrid", "\(item.arrID)")])
            : try await json("providers/episodes", query: [("episodeid", "\(item.arrID)")])
        return (j["data"]?.arrayValue ?? []).map(BazarrCandidate.init).sorted { $0.score > $1.score }
    }

    public func download(_ c: BazarrCandidate, for item: BazarrItem) async throws {
        var q: [(String, String)] = [("hi", c.hearingImpaired ? "True" : "False"), ("forced", c.forced ? "True" : "False"),
                                     ("original_format", c.originalFormat ? "True" : "False"), ("provider", c.provider), ("subtitle", c.subtitleToken)]
        if item.kind == .movie { q.append(("radarrid", "\(item.arrID)")); try await send(.post, "providers/movies", query: q) }
        else { q += [("seriesid", "\(item.seriesID ?? 0)"), ("episodeid", "\(item.arrID)")]; try await send(.post, "providers/episodes", query: q) }
    }

    /// Let Bazarr pick and download the best subtitle for a missing language.
    public func searchMissing(_ item: BazarrItem, language: BazarrLanguage) async throws {
        var q: [(String, String)] = [("language", language.code2), ("forced", language.forced ? "True" : "False"),
                                     ("hi", language.hearingImpaired ? "True" : "False")]
        if item.kind == .movie { q.append(("radarrid", "\(item.arrID)")); try await send(.patch, "movies/subtitles", query: q) }
        else { q += [("seriesid", "\(item.seriesID ?? 0)"), ("episodeid", "\(item.arrID)")]; try await send(.patch, "episodes/subtitles", query: q) }
    }

    /// Re-time an existing subtitle against the audio track.
    public func sync(_ item: BazarrItem, subtitle: BazarrLanguage) async throws {
        guard let path = subtitle.path else { return }
        try await send(.patch, "subtitles", query: [("action", "sync"), ("language", subtitle.code2), ("path", path),
                                                    ("type", item.kind == .movie ? "movie" : "episode"), ("id", "\(item.arrID)"),
                                                    ("forced", Self.flag(subtitle.forced)), ("hi", Self.flag(subtitle.hearingImpaired))])
    }

    public func history(_ kind: BazarrItem.Kind, length: Int = 50) async throws -> [BazarrHistoryEntry] {
        let j = try await json(kind == .movie ? "movies/history" : "episodes/history", query: [("start", "0"), ("length", "\(length)")])
        return (j["data"]?.arrayValue ?? []).enumerated().map { i, e in
            BazarrHistoryEntry(id: "\(kind)\(i)\(e["timestamp"]?.stringValue ?? "")",
                               title: e["title"]?.stringValue ?? e["seriesTitle"]?.stringValue ?? "",
                               action: e["description"]?.stringValue ?? "", language: e["language"]?["name"]?.stringValue,
                               provider: e["provider"]?.stringValue, score: e["score"]?.stringValue, date: e["parsed_timestamp"]?.stringValue ?? e["timestamp"]?.stringValue)
        }
    }

    public func languageProfiles() async throws -> [(id: Int, name: String)] {
        (try await http.decode([JSONValue].self, .get, "/api/system/languages/profiles")).compactMap { p in
            p["profileId"]?.intValue.map { ($0, p["name"]?.stringValue ?? "") }
        }
    }

    // MARK: Library (per-title status)

    public func series() async throws -> [BazarrSeries] {
        (try await json("series", query: [("start", "0"), ("length", "-1")])["data"]?.arrayValue ?? []).map(BazarrSeries.init)
    }

    /// Languages Bazarr knows; `enabledOnly` keeps the ones turned on in its settings.
    public func languages(enabledOnly: Bool = true) async throws -> [BazarrLanguageChoice] {
        (try await http.decode([JSONValue].self, .get, "/api/system/languages")).compactMap { l in
            guard let code = l["code2"]?.stringValue, !enabledOnly || l["enabled"]?.boolValue == true else { return nil }
            return BazarrLanguageChoice(code2: code, name: l["name"]?.stringValue ?? code)
        }
    }

    /// Where an item's subtitles live, plus the id fields Bazarr needs to find it.
    static func itemParams(_ item: BazarrItem) -> (path: String, ids: [(String, String)]) {
        item.kind == .movie
            ? ("movies/subtitles", [("radarrid", "\(item.arrID)")])
            : ("episodes/subtitles", [("seriesid", "\(item.seriesID ?? 0)"), ("episodeid", "\(item.arrID)")])
    }

    static func flag(_ b: Bool) -> String { b ? "True" : "False" }

    /// The multipart request that uploads a subtitle file (`POST /api/{movies|episodes}/subtitles`).
    static func uploadRequest(_ item: BazarrItem, language: String, forced: Bool, hearingImpaired: Bool,
                              filename: String, data: Data) -> (path: String, body: RequestBody) {
        let p = itemParams(item)
        let fields = p.ids + [("language", language), ("forced", flag(forced)), ("hi", flag(hearingImpaired))]
        let ext = filename.split(separator: ".").last.map { $0.lowercased() } ?? ""
        let type = ext == "srt" ? "application/x-subrip" : ext == "vtt" ? "text/vtt" : "application/octet-stream"
        return (p.path, DownloadClientSupport.multipart(fields: fields, fileField: "file", filename: filename, contentType: type, data: data))
    }

    /// Add a subtitle file of your own to a movie or an episode.
    public func upload(_ item: BazarrItem, language: String, forced: Bool = false, hearingImpaired: Bool = false,
                       filename: String, data: Data) async throws {
        let r = Self.uploadRequest(item, language: language, forced: forced, hearingImpaired: hearingImpaired, filename: filename, data: data)
        try await http.send(.post, "/api/" + r.path, body: r.body)
    }

    static func deleteQuery(_ item: BazarrItem, subtitle: BazarrLanguage) -> [(String, String)] {
        itemParams(item).ids + [("language", subtitle.code2), ("forced", flag(subtitle.forced)),
                                ("hi", flag(subtitle.hearingImpaired)), ("path", subtitle.path ?? "")]
    }

    /// Delete one subtitle file from disk.
    public func delete(_ item: BazarrItem, subtitle: BazarrLanguage) async throws {
        try await send(.delete, Self.itemParams(item).path, query: Self.deleteQuery(item, subtitle: subtitle))
    }

    // MARK: Providers and blacklist

    /// Providers currently throttled, with the reason and the next retry.
    public func providers() async throws -> [BazarrProvider] {
        (try await json("providers")["data"]?.arrayValue ?? []).map(BazarrProvider.init)
    }

    /// Clear every provider's throttling so they're used again right away.
    public func resetProviders() async throws {
        try await send(.post, "providers", form: [("action", "reset")])
    }

    public func blacklist(_ kind: BazarrItem.Kind, length: Int = 200) async throws -> [BazarrBlacklistEntry] {
        let j = try await json(kind == .movie ? "movies/blacklist" : "episodes/blacklist", query: [("start", "0"), ("length", "\(length)")])
        return (j["data"]?.arrayValue ?? []).map { BazarrBlacklistEntry($0, kind: kind) }
    }

    /// Let Bazarr download this subtitle again.
    public func removeFromBlacklist(_ entry: BazarrBlacklistEntry) async throws {
        try await send(.delete, entry.kind == .movie ? "movies/blacklist" : "episodes/blacklist",
                       query: [("provider", entry.provider), ("subs_id", entry.subsID)])
    }

    /// Search every wanted subtitle now (Bazarr's scheduled task, run on demand).
    public func searchAllWanted(_ kind: BazarrItem.Kind) async throws {
        try await send(.post, "system/tasks", query: [("taskid", kind == .movie ? "wanted_search_missing_subtitles_movies" : "wanted_search_missing_subtitles_series")])
    }
}
