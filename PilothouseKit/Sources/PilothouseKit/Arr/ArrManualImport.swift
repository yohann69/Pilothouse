import Foundation

/// Why Radarr/Sonarr refuses to import a file automatically.
public struct ArrRejection: Codable, Sendable, Hashable {
    public var reason: String?
    /// Older servers send `message` instead of `reason`.
    public var message: String?
    /// "permanent" or "temporary".
    public var type: String?

    public init(reason: String?, type: String? = "permanent") { self.reason = reason; self.type = type }

    public var text: String { reason ?? message ?? "Rejected" }
    public var isPermanent: Bool { (type ?? "permanent").lowercased() == "permanent" }
}

/// A candidate file returned by `GET /api/v3/manualimport` (shared shape between Radarr and Sonarr).
public struct ArrManualImportItem: Codable, Sendable, Hashable, Identifiable {
    /// Server-side hash of the path (not stable across scans).
    public var itemId: Int?
    public var path: String
    public var relativePath: String?
    public var folderName: String?
    public var name: String?
    public var size: Int64?
    public var quality: ArrQuality?
    public var languages: [ArrLanguage]?
    public var releaseGroup: String?
    public var qualityWeight: Int?
    public var downloadId: String?
    public var customFormats: [ArrCustomFormat]?
    public var customFormatScore: Int?
    public var indexerFlags: Int?
    public var releaseType: String?
    public var rejections: [ArrRejection]?
    // Radarr
    public var movie: RadarrMovie?
    // Sonarr
    public var series: SonarrSeries?
    public var seasonNumber: Int?
    public var episodes: [SonarrEpisode]?

    public var id: String { path }
    public var fileName: String { relativePath ?? (path as NSString).lastPathComponent }
    public var isRejected: Bool { !(rejections ?? []).isEmpty }

    enum CodingKeys: String, CodingKey {
        case itemId = "id"
        case path, relativePath, folderName, name, size, quality, languages, releaseGroup, qualityWeight, downloadId
        case customFormats, customFormatScore, indexerFlags, releaseType, rejections, movie, series, seasonNumber, episodes
    }
}

/// How a manual import moves files out of the download folder.
public enum ArrImportMode: String, CaseIterable, Sendable, Identifiable, Codable {
    case move, copy
    public var id: String { rawValue }
    public var label: String { self == .move ? "Move" : "Copy" }
}

/// One file of a `ManualImport` command.
public struct ArrManualImportFile: Codable, Sendable, Hashable {
    public var path: String
    public var folderName: String?
    public var movieId: Int?
    public var seriesId: Int?
    public var seasonNumber: Int?
    public var episodeIds: [Int]?
    public var quality: ArrQuality?
    public var languages: [ArrLanguage]?
    public var releaseGroup: String?
    public var downloadId: String?
    public var indexerFlags: Int?
    public var releaseType: String?

    public init(path: String, folderName: String? = nil, movieId: Int? = nil, seriesId: Int? = nil, seasonNumber: Int? = nil,
                episodeIds: [Int]? = nil, quality: ArrQuality?, languages: [ArrLanguage]?, releaseGroup: String? = nil,
                downloadId: String? = nil, indexerFlags: Int? = 0, releaseType: String? = nil) {
        self.path = path; self.folderName = folderName; self.movieId = movieId; self.seriesId = seriesId
        self.seasonNumber = seasonNumber; self.episodeIds = episodeIds; self.quality = quality; self.languages = languages
        self.releaseGroup = releaseGroup; self.downloadId = downloadId; self.indexerFlags = indexerFlags; self.releaseType = releaseType
    }
}

public enum ArrManualImport {
    /// Body of `POST /api/v3/command` for a manual import.
    public static func commandBody(files: [ArrManualImportFile], mode: ArrImportMode) throws -> JSONValue {
        let encoded = try JSONCoding.decoder.decode(JSONValue.self, from: JSONCoding.encoder.encode(files))
        return ["name": "ManualImport", "files": encoded, "importMode": .string(mode.rawValue)]
    }
}

/// A quality known to the server (`GET /api/v3/qualitydefinition`).
public struct ArrQualityDefinition: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var title: String?
    public var weight: Int?
    public var quality: ArrQualityInfo
}

public extension ArrClient {
    /// Files the server would import from a folder or a tracked download.
    func manualImportCandidates(folder: String? = nil, downloadId: String? = nil, filterExistingFiles: Bool = true) async throws -> [ArrManualImportItem] {
        var q: [(String, String)] = []
        if let folder, !folder.isEmpty { q.append(("folder", folder)) }
        if let downloadId, !downloadId.isEmpty { q.append(("downloadId", downloadId)) }
        q.append(("filterExistingFiles", "\(filterExistingFiles)"))
        return try await get([ArrManualImportItem].self, "manualimport", query: q)
    }

    /// Queue a `ManualImport` command.
    @discardableResult
    func manualImport(files: [ArrManualImportFile], mode: ArrImportMode) async throws -> ArrCommand {
        let v = try await post("command", ArrManualImport.commandBody(files: files, mode: mode))
        return try v.decode(ArrCommand.self)
    }

    func qualityDefinitions() async throws -> [ArrQualityDefinition] { try await get([ArrQualityDefinition].self, "qualitydefinition") }
    func languages() async throws -> [ArrLanguage] { try await get([ArrLanguage].self, "language") }
}
