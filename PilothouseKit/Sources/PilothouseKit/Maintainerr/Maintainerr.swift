import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A Maintainerr collection ("Leaving soon"-style): media gathered by a rule group, deleted after N days.
public struct MaintainerrCollection: Sendable, Hashable, Identifiable {
    public var id: Int
    public var title: String
    public var description: String?
    public var isActive: Bool
    public var type: String                 // movie | show | season | episode
    public var deleteAfterDays: Int?
    public var mediaCount: Int
    public var totalSize: Int64
    public var libraryID: String?
    public var arrAction: Int?              // 0 delete, 1 unmonitor+delete files, …

    init(_ j: JSONValue) {
        id = j["id"]?.intValue ?? 0
        title = j["title"]?.stringValue ?? ""
        description = j["description"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        isActive = j["isActive"]?.boolValue ?? true
        type = j["type"]?.stringValue ?? "movie"
        deleteAfterDays = j["deleteAfterDays"]?.intValue
        mediaCount = j["mediaCount"]?.intValue ?? j["media"]?.arrayValue?.count ?? 0
        totalSize = Int64(j["totalSizeBytes"]?.doubleValue ?? 0)
        libraryID = j["libraryId"]?.stringValue
        arrAction = j["arrAction"]?.intValue
    }
}

/// One title in a collection, with the date it will be removed.
public struct MaintainerrMedia: Sendable, Hashable, Identifiable {
    public var id: Int
    public var collectionID: Int
    public var mediaServerID: String
    public var title: String
    public var tmdbID: Int?
    public var tvdbID: Int?
    public var imdbID: String?
    public var addedToCollection: Date?
    public var deleteDate: Date?
    public var posterURL: URL?
    public var size: Int64
    public var isManual: Bool
    /// For episodes and seasons: the show, season and episode numbers.
    public var showTitle: String?
    public var season: Int?
    public var episode: Int?
    public var isEpisodeLevel: Bool { showTitle != nil }

    init(_ j: JSONValue, deleteAfterDays: Int?) {
        id = j["id"]?.intValue ?? 0
        collectionID = j["collectionId"]?.intValue ?? 0
        mediaServerID = j["mediaServerId"]?.stringValue ?? j["plexId"]?.stringValue ?? ""
        title = j["mediaData"]?["title"]?.stringValue ?? ""
        tmdbID = j["tmdbId"]?.intValue
        tvdbID = j["tvdbId"]?.intValue
        imdbID = j["mediaData"]?["providerIds"]?["imdb"]?.arrayValue?.first?.stringValue
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        addedToCollection = j["addDate"]?.stringValue.flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        if let a = addedToCollection, let d = deleteAfterDays { deleteDate = a.addingTimeInterval(Double(d) * 86_400) }
        posterURL = j["image_path"]?.stringValue.flatMap(URL.init(string:))
        size = Int64(j["sizeBytes"]?.doubleValue ?? 0)
        isManual = j["isManual"]?.boolValue ?? false
        let type = j["mediaData"]?["type"]?.stringValue
        if type == "episode" || type == "season" {
            showTitle = j["mediaData"]?["grandparentTitle"]?.stringValue ?? j["mediaData"]?["parentTitle"]?.stringValue
            season = type == "episode" ? j["mediaData"]?["parentIndex"]?.intValue : j["mediaData"]?["index"]?.intValue
            episode = type == "episode" ? j["mediaData"]?["index"]?.intValue : nil
        }
    }

    /// Whole days left before deletion (0 = today).
    public var daysLeft: Int? {
        deleteDate.map { max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now), to: $0).day ?? 0) }
    }
}

public struct MaintainerrRuleGroup: Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var description: String?
    public var isActive: Bool
    public var collectionID: Int?
    public var dataType: String
    public var ruleCount: Int
    public var schedule: String?
    init(_ j: JSONValue) {
        id = j["id"]?.intValue ?? 0
        name = j["name"]?.stringValue ?? ""
        description = j["description"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        isActive = j["isActive"]?.boolValue ?? true
        collectionID = j["collectionId"]?.intValue
        dataType = j["dataType"]?.stringValue ?? ""
        ruleCount = j["rules"]?.arrayValue?.count ?? 0
        schedule = j["ruleHandlerCronSchedule"]?.stringValue
    }
}

public struct MaintainerrExclusion: Sendable, Hashable, Identifiable {
    public var id: Int
    public var mediaServerID: String
    public var ruleGroupID: Int?
    public var title: String?
}

/// Maintainerr (rules that clean up the library): collections, their content and deletion dates,
/// rule groups, exclusions and running the rules.
public final class MaintainerrClient: Sendable {
    public let http: HTTPClient

    public init(config: ServiceConfig) {
        http = HTTPClient(config: config, authHeaders: config.apiKey.isEmpty ? [:] : ["X-Api-Key": config.apiKey])
    }

    private func json(_ path: String, query: [(String, String)] = []) async throws -> JSONValue {
        try await http.decode(JSONValue.self, .get, "/api/" + path, query: query)
    }

    public func status() async throws -> (version: String, updateAvailable: Bool) {
        let j = try await json("app/status")
        return (j["version"]?.stringValue ?? "", j["updateAvailable"]?.boolValue ?? false)
    }

    public func collections() async throws -> [MaintainerrCollection] {
        (try await json("collections").arrayValue ?? []).map(MaintainerrCollection.init)
    }

    /// Every title in a collection (paged under the hood).
    public func media(in collection: MaintainerrCollection) async throws -> [MaintainerrMedia] {
        var out: [MaintainerrMedia] = []
        var page = 1
        while page < 50 {
            let j = try await json("collections/media/\(collection.id)/content/\(page)", query: [("size", "100")])
            let items = (j["items"]?.arrayValue ?? []).map { MaintainerrMedia($0, deleteAfterDays: collection.deleteAfterDays) }
            out += items
            if items.count < 100 || out.count >= (j["totalSize"]?.intValue ?? 0) { break }
            page += 1
        }
        return out
    }

    public func ruleGroups() async throws -> [MaintainerrRuleGroup] {
        (try await json("rules").arrayValue ?? []).map(MaintainerrRuleGroup.init)
    }

    public func exclusions(ruleGroupID: Int) async throws -> [MaintainerrExclusion] {
        let j = try await json("collections/exclusions/\(ruleGroupID)/content/1", query: [("size", "500")])
        return (j["items"]?.arrayValue ?? []).compactMap { e in
            guard let id = e["id"]?.intValue else { return nil }
            return MaintainerrExclusion(id: id, mediaServerID: e["mediaServerId"]?.stringValue ?? "", ruleGroupID: e["ruleGroupId"]?.intValue,
                                        title: e["mediaData"]?["title"]?.stringValue)
        }
    }

    /// Keeps a title out of one rule group (or all of them when `ruleGroupID` is nil).
    public func exclude(mediaServerID: String, ruleGroupID: Int?) async throws {
        var body: [String: JSONValue] = ["mediaId": .string(mediaServerID), "action": 0]
        if let ruleGroupID { body["ruleGroupId"] = JSONValue(ruleGroupID) }
        _ = try await http.send(.post, "/api/rules/exclusion", body: try .encode(JSONValue.object(body)))
    }

    public func removeExclusion(id: Int) async throws {
        _ = try await http.send(.delete, "/api/rules/exclusion/\(id)")
    }

    /// Runs every rule group now.
    public func runRules() async throws { _ = try await http.send(.post, "/api/rules/execute") }

    /// Starts the collection handler (performs due deletions).
    public func handleCollections() async throws { _ = try await http.send(.post, "/api/collections/handle") }
}
