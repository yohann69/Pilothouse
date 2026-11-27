import Foundation

/// How `tags` are applied by the Servarr bulk editor.
public enum ArrApplyTags: String, CaseIterable, Sendable, Identifiable {
    case add, remove, replace
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .add: "Add"
        case .remove: "Remove"
        case .replace: "Replace"
        }
    }
}

/// Changes for `PUT /api/v3/{movie|series}/editor`. A nil field is left untouched on the server.
public struct ArrEditorChanges: Sendable, Hashable {
    public var monitored: Bool?
    public var qualityProfileId: Int?
    public var rootFolderPath: String?
    public var moveFiles = false
    /// Tags to apply; nil leaves tags untouched.
    public var tags: [Int]?
    public var applyTags: ArrApplyTags = .add
    /// Radarr only.
    public var minimumAvailability: String?
    /// Sonarr only.
    public var seriesType: String?
    /// Sonarr only.
    public var seasonFolder: Bool?

    public init(monitored: Bool? = nil, qualityProfileId: Int? = nil, rootFolderPath: String? = nil, moveFiles: Bool = false,
                tags: [Int]? = nil, applyTags: ArrApplyTags = .add, minimumAvailability: String? = nil,
                seriesType: String? = nil, seasonFolder: Bool? = nil) {
        self.monitored = monitored
        self.qualityProfileId = qualityProfileId
        self.rootFolderPath = rootFolderPath
        self.moveFiles = moveFiles
        self.tags = tags
        self.applyTags = applyTags
        self.minimumAvailability = minimumAvailability
        self.seriesType = seriesType
        self.seasonFolder = seasonFolder
    }

    public var isEmpty: Bool {
        monitored == nil && qualityProfileId == nil && rootFolderPath == nil && tags == nil
            && minimumAvailability == nil && seriesType == nil && seasonFolder == nil
    }

    /// Request body for the editor endpoint; `idsKey` is `movieIds` (Radarr) or `seriesIds` (Sonarr).
    public func body(idsKey: String, ids: [Int]) -> JSONValue {
        var b: [String: JSONValue] = [idsKey: JSONValue(ids)]
        if let monitored { b["monitored"] = .bool(monitored) }
        if let qualityProfileId { b["qualityProfileId"] = JSONValue(qualityProfileId) }
        if let rootFolderPath {
            b["rootFolderPath"] = .string(rootFolderPath)
            b["moveFiles"] = .bool(moveFiles)
        }
        if let tags {
            b["tags"] = JSONValue(tags)
            b["applyTags"] = .string(applyTags.rawValue)
        }
        if let minimumAvailability { b["minimumAvailability"] = .string(minimumAvailability) }
        if let seriesType { b["seriesType"] = .string(seriesType) }
        if let seasonFolder { b["seasonFolder"] = .bool(seasonFolder) }
        return .object(b)
    }
}

/// One file rename proposed by `GET /api/v3/rename` (Radarr movie files or Sonarr episode files).
public struct ArrRenameItem: Codable, Sendable, Hashable, Identifiable {
    public var movieId: Int?
    public var movieFileId: Int?
    public var seriesId: Int?
    public var seasonNumber: Int?
    public var episodeNumbers: [Int]?
    public var episodeFileId: Int?
    public var existingPath: String
    public var newPath: String

    public var fileId: Int { movieFileId ?? episodeFileId ?? 0 }
    public var id: Int { fileId }
}

/// Bulk monitoring presets for Sonarr's season pass.
public enum SonarrSeasonPassPreset: String, CaseIterable, Sendable, Identifiable {
    /// `latestSeason` is accepted by both Sonarr v3 and v4 (v4 treats it as `lastSeason`).
    case all, latestSeason, none
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .all: "Monitor All Seasons"
        case .latestSeason: "Monitor Latest Season Only"
        case .none: "Unmonitor All"
        }
    }
}

public extension RadarrClient {
    /// `PUT /movie/editor`.
    func editMovies(ids: [Int], _ changes: ArrEditorChanges) async throws {
        try await put("movie/editor", changes.body(idsKey: "movieIds", ids: ids))
    }

    static func deleteEditorBody(ids: [Int], deleteFiles: Bool, addExclusion: Bool) -> JSONValue {
        ["movieIds": JSONValue(ids), "deleteFiles": .bool(deleteFiles), "addImportExclusion": .bool(addExclusion)]
    }

    /// `DELETE /movie/editor`.
    func deleteMovies(ids: [Int], deleteFiles: Bool, addExclusion: Bool) async throws {
        try await delete("movie/editor", body: Self.deleteEditorBody(ids: ids, deleteFiles: deleteFiles, addExclusion: addExclusion))
    }

    func renamePreview(movieId: Int) async throws -> [ArrRenameItem] {
        try await get([ArrRenameItem].self, "rename", query: [("movieId", "\(movieId)")])
    }

    /// Renames the given movie files (`RenameFiles` command).
    func renameFiles(movieId: Int, fileIds: [Int]) async throws {
        try await command("RenameFiles", ["movieId": JSONValue(movieId), "files": JSONValue(fileIds)])
    }
}

public extension SonarrClient {
    /// `PUT /series/editor`.
    func editSeries(ids: [Int], _ changes: ArrEditorChanges) async throws {
        try await put("series/editor", changes.body(idsKey: "seriesIds", ids: ids))
    }

    static func deleteEditorBody(ids: [Int], deleteFiles: Bool, addExclusion: Bool) -> JSONValue {
        ["seriesIds": JSONValue(ids), "deleteFiles": .bool(deleteFiles), "addImportListExclusion": .bool(addExclusion)]
    }

    /// `DELETE /series/editor`.
    func deleteSeries(ids: [Int], deleteFiles: Bool, addExclusion: Bool) async throws {
        try await delete("series/editor", body: Self.deleteEditorBody(ids: ids, deleteFiles: deleteFiles, addExclusion: addExclusion))
    }

    static func seasonPassBody(seriesIds: [Int], preset: SonarrSeasonPassPreset) -> JSONValue {
        [
            "series": .array(seriesIds.map { ["id": JSONValue($0), "monitored": .bool(preset != .none)] }),
            "monitoringOptions": ["monitor": .string(preset.rawValue)]
        ]
    }

    /// `POST /seasonpass`: applies a monitoring preset to the seasons and episodes of many series at once.
    func seasonPass(seriesIds: [Int], preset: SonarrSeasonPassPreset) async throws {
        try await post("seasonpass", Self.seasonPassBody(seriesIds: seriesIds, preset: preset))
    }

    func renamePreview(seriesId: Int, seasonNumber: Int? = nil) async throws -> [ArrRenameItem] {
        var q: [(String, String)] = [("seriesId", "\(seriesId)")]
        if let seasonNumber { q.append(("seasonNumber", "\(seasonNumber)")) }
        return try await get([ArrRenameItem].self, "rename", query: q)
    }

    /// Renames the given episode files (`RenameFiles` command).
    func renameFiles(seriesId: Int, fileIds: [Int]) async throws {
        try await command("RenameFiles", ["seriesId": JSONValue(seriesId), "files": JSONValue(fileIds)])
    }

    /// `SeriesSearch` only takes one series, so queue one command per series.
    func searchSeries(ids: [Int]) async throws {
        for id in ids { try await searchSeries(id: id) }
    }
}
