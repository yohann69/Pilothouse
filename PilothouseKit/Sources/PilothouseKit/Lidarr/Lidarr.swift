import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LidarrStatistics: Codable, Sendable, Hashable {
    public var albumCount: Int?
    public var trackFileCount: Int?
    public var trackCount: Int?
    public var totalTrackCount: Int?
    public var sizeOnDisk: Int64?
    public var percentOfTracks: Double?
}

public struct LidarrArtist: Codable, Sendable, Hashable, Identifiable {
    public var id: Int?
    public var artistName: String
    public var foreignArtistId: String?          // MusicBrainz id
    public var overview: String?
    public var artistType: String?
    public var disambiguation: String?
    public var status: String?
    public var monitored: Bool?
    public var path: String?
    public var qualityProfileId: Int?
    public var metadataProfileId: Int?
    public var genres: [String]?
    public var images: [ArrImage]?
    public var remotePoster: String?
    public var statistics: LidarrStatistics?
    public var added: Date?
    public var tags: [Int]?
    public var stableID: String { id.map(String.init) ?? foreignArtistId ?? artistName }
}

public struct LidarrRelease: Codable, Sendable, Hashable {
    public var id: Int?
    public var title: String?
    public var format: String?
    public var trackCount: Int?
    public var monitored: Bool?
}

public struct LidarrAlbum: Codable, Sendable, Hashable, Identifiable {
    public var id: Int?
    public var title: String
    public var artistId: Int?
    public var foreignAlbumId: String?
    public var albumType: String?
    public var secondaryTypes: [String]?
    public var releaseDate: Date?
    public var monitored: Bool?
    public var overview: String?
    public var genres: [String]?
    public var images: [ArrImage]?
    public var remoteCover: String?
    public var statistics: LidarrStatistics?
    public var releases: [LidarrRelease]?
    public var artist: LidarrArtist?
    public var stableID: String { id.map(String.init) ?? foreignAlbumId ?? title }
    public var year: Int? { releaseDate.map { Calendar.current.component(.year, from: $0) } }
}

public struct LidarrTrack: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var title: String?
    public var trackNumber: String?
    public var absoluteTrackNumber: Int?
    public var mediumNumber: Int?
    public var duration: Int?                    // milliseconds
    public var hasFile: Bool?
    public var trackFileId: Int?
    public var explicit: Bool?
}

public struct LidarrTrackFile: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var path: String?
    public var size: Int64?
    public var quality: ArrQualityWrapper?
    public var mediaInfo: LidarrMediaInfo?
}

public struct LidarrMediaInfo: Codable, Sendable, Hashable {
    public var audioFormat: String?
    public var audioBitrate: String?
    public var audioChannels: Double?
    public var audioBits: String?
    public var audioSampleRate: String?
}

public struct ArrQualityWrapper: Codable, Sendable, Hashable {
    public struct Quality: Codable, Sendable, Hashable { public var id: Int?; public var name: String? }
    public var quality: Quality?
}

/// Lidarr (API v1): artists, albums (with editions), tracks and files, monitoring, searches.
public final class LidarrClient: ArrClient, @unchecked Sendable {
    public init(config: ServiceConfig) { super.init(config: config, apiVersion: "v1") }

    public func artists() async throws -> [LidarrArtist] { try await get([LidarrArtist].self, "artist") }
    public func artist(id: Int) async throws -> LidarrArtist { try await get(LidarrArtist.self, "artist/\(id)") }
    public func albums(artistID: Int? = nil) async throws -> [LidarrAlbum] {
        try await get([LidarrAlbum].self, "album", query: artistID.map { [("artistId", "\($0)")] } ?? [])
    }
    public func tracks(albumID: Int) async throws -> [LidarrTrack] { try await get([LidarrTrack].self, "track", query: [("albumId", "\(albumID)")]) }
    public func trackFiles(albumID: Int) async throws -> [LidarrTrackFile] {
        try await get([LidarrTrackFile].self, "trackfile", query: [("albumId", "\(albumID)")])
    }
    public func metadataProfiles() async throws -> [ArrQualityProfile] { try await get([ArrQualityProfile].self, "metadataprofile") }

    /// MusicBrainz-backed artist search, for adding.
    public func lookupArtist(_ term: String) async throws -> [LidarrArtist] {
        try await get([LidarrArtist].self, "artist/lookup", query: [("term", term)])
    }

    @discardableResult
    public func addArtist(_ artist: LidarrArtist, rootFolder: String, qualityProfileID: Int, metadataProfileID: Int,
                          monitor: String = "all", search: Bool = true) async throws -> LidarrArtist {
        var body = try JSONCoding.decoder.decode(JSONValue.self, from: JSONCoding.encoder.encode(artist))
        body["id"] = nil
        body["rootFolderPath"] = .string(rootFolder)
        body["qualityProfileId"] = JSONValue(qualityProfileID)
        body["metadataProfileId"] = JSONValue(metadataProfileID)
        body["monitored"] = true
        body["addOptions"] = .object(["monitor": .string(monitor), "searchForMissingAlbums": .bool(search)])
        let out = try await post("artist", body)
        return try JSONCoding.decoder.decode(LidarrArtist.self, from: JSONCoding.encoder.encode(out))
    }

    public func deleteArtist(id: Int, deleteFiles: Bool) async throws {
        try await delete("artist/\(id)", query: [("deleteFiles", deleteFiles ? "true" : "false")])
    }

    public func setAlbumsMonitored(_ ids: [Int], monitored: Bool) async throws {
        try await put("album/monitor", ["albumIds": JSONValue(ids), "monitored": .bool(monitored)])
    }

    public func searchAlbums(_ ids: [Int]) async throws { _ = try await command("AlbumSearch", ["albumIds": JSONValue(ids)]) }
    public func searchArtist(_ id: Int) async throws { _ = try await command("ArtistSearch", ["artistId": JSONValue(id)]) }
    public func refreshArtist(_ id: Int) async throws { _ = try await command("RefreshArtist", ["artistId": JSONValue(id)]) }

    public func wantedMissing(page: Int = 1, pageSize: Int = 50) async throws -> ArrPage<LidarrAlbum> {
        try await get(ArrPage<LidarrAlbum>.self, "wanted/missing", query: [("page", "\(page)"), ("pageSize", "\(pageSize)"), ("includeArtist", "true")])
    }

    /// Lidarr root folders need default profiles.
    public func addMusicRootFolder(path: String, name: String, qualityProfileID: Int, metadataProfileID: Int) async throws {
        try await post("rootfolder", .object(["path": .string(path), "name": .string(name), "defaultQualityProfileId": JSONValue(qualityProfileID),
                                              "defaultMetadataProfileId": JSONValue(metadataProfileID), "defaultMonitorOption": "all",
                                              "defaultNewItemMonitorOption": "all", "defaultTags": .array([])]))
    }

    public func imageURL(_ image: ArrImage?, width: Int? = nil) -> URL? { posterURL(image, http: http, width: width) }
}
