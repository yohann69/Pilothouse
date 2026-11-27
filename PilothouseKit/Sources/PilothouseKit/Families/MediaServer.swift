import Foundation

// MARK: - Media server family (Plex, Jellyfin, Emby)
//
// One model for every media server. Providers map their own API to these types so the
// Library UI and the player never depend on a specific product.

public enum MSLibraryType: String, Codable, Sendable, Hashable {
    case movies, shows, music, photos, mixed, other
}

public struct MSLibrary: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var type: MSLibraryType
    public var itemCount: Int?
    public var art: String?
    public var updatedAt: Date?
    public init(id: String, title: String, type: MSLibraryType, itemCount: Int? = nil, art: String? = nil, updatedAt: Date? = nil) {
        self.id = id; self.title = title; self.type = type; self.itemCount = itemCount; self.art = art; self.updatedAt = updatedAt
    }
}

public enum MSStreamType: String, Codable, Sendable, Hashable { case video, audio, subtitle }

/// HDR family of a video stream.
public enum MSDynamicRange: String, Codable, Sendable, Hashable {
    case sdr, hdr10, hdr10Plus, hlg, dolbyVision
    public var label: String {
        switch self { case .sdr: "SDR"; case .hdr10: "HDR10"; case .hdr10Plus: "HDR10+"; case .hlg: "HLG"; case .dolbyVision: "Dolby Vision" }
    }
}

public struct MSStream: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var type: MSStreamType
    public var index: Int?             // position inside the container
    public var codec: String           // lowercase: hevc, h264, av1, eac3, truehd, dts, aac, pgs, ass, srt…
    public var profile: String?        // e.g. "main 10", "dts-hd ma"
    public var language: String?       // display language ("English")
    public var languageCode: String?   // ISO 639-2/3 ("eng")
    public var title: String?          // stream title from the file
    public var displayTitle: String    // server-provided summary ("English (TrueHD 7.1 Atmos)")
    public var channels: Int?
    public var bitrate: Int?           // kbps
    public var isDefault: Bool
    public var isForced: Bool
    public var isHearingImpaired: Bool
    public var isSelected: Bool        // server-side remembered choice
    public var isExternal: Bool        // sidecar subtitle file
    public var externalURLPath: String? // path to download a sidecar subtitle
    // Video specifics
    public var width: Int?
    public var height: Int?
    public var bitDepth: Int?
    public var frameRate: Double?
    public var dynamicRange: MSDynamicRange?
    public var doviProfile: Int?
    public var isAtmos: Bool

    public init(id: String, type: MSStreamType, index: Int? = nil, codec: String, profile: String? = nil, language: String? = nil,
                languageCode: String? = nil, title: String? = nil, displayTitle: String, channels: Int? = nil, bitrate: Int? = nil,
                isDefault: Bool = false, isForced: Bool = false, isHearingImpaired: Bool = false, isSelected: Bool = false,
                isExternal: Bool = false, externalURLPath: String? = nil, width: Int? = nil, height: Int? = nil, bitDepth: Int? = nil,
                frameRate: Double? = nil, dynamicRange: MSDynamicRange? = nil, doviProfile: Int? = nil, isAtmos: Bool = false) {
        self.id = id; self.type = type; self.index = index; self.codec = codec.lowercased(); self.profile = profile
        self.language = language; self.languageCode = languageCode; self.title = title; self.displayTitle = displayTitle
        self.channels = channels; self.bitrate = bitrate; self.isDefault = isDefault; self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired; self.isSelected = isSelected; self.isExternal = isExternal
        self.externalURLPath = externalURLPath; self.width = width; self.height = height; self.bitDepth = bitDepth
        self.frameRate = frameRate; self.dynamicRange = dynamicRange; self.doviProfile = doviProfile; self.isAtmos = isAtmos
    }

    /// Image-based subtitles need the lossless engine (or a burn-in transcode).
    public var isImageSubtitle: Bool { ["pgs", "hdmv_pgs_subtitle", "pgssub", "vobsub", "dvd_subtitle", "dvdsub", "dvb_subtitle"].contains(codec) }
}

/// One file of a media version (multi-part movies have several).
public struct MSPart: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var file: String?
    public var size: Int64?
    public var container: String?      // mkv, mp4, avi…
    public var duration: TimeInterval?
    public var streams: [MSStream]
    public init(id: String, file: String? = nil, size: Int64? = nil, container: String? = nil, duration: TimeInterval? = nil, streams: [MSStream]) {
        self.id = id; self.file = file; self.size = size; self.container = container?.lowercased(); self.duration = duration; self.streams = streams
    }
    public var video: MSStream? { streams.first { $0.type == .video } }
    public var audio: [MSStream] { streams.filter { $0.type == .audio } }
    public var subtitles: [MSStream] { streams.filter { $0.type == .subtitle } }
}

/// One version of an item (4K, 1080p, an edition…).
public struct MSMedia: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String?           // edition / version label
    public var bitrate: Int?           // kbps
    public var width: Int?
    public var height: Int?
    public var container: String?
    public var videoCodec: String?
    public var audioCodec: String?
    public var audioChannels: Int?
    public var duration: TimeInterval?
    public var parts: [MSPart]
    public init(id: String, name: String? = nil, bitrate: Int? = nil, width: Int? = nil, height: Int? = nil, container: String? = nil,
                videoCodec: String? = nil, audioCodec: String? = nil, audioChannels: Int? = nil, duration: TimeInterval? = nil, parts: [MSPart]) {
        self.id = id; self.name = name; self.bitrate = bitrate; self.width = width; self.height = height; self.container = container
        self.videoCodec = videoCodec; self.audioCodec = audioCodec; self.audioChannels = audioChannels; self.duration = duration; self.parts = parts
    }

    /// "4K", "1080p"…
    public var resolutionLabel: String? {
        guard let h = height ?? parts.first?.video?.height, let w = width ?? parts.first?.video?.width else { return nil }
        if w >= 3800 || h >= 2100 { return "4K" }
        if w >= 1900 || h >= 1000 { return "1080p" }
        if w >= 1200 || h >= 700 { return "720p" }
        return "SD"
    }
    public var dynamicRange: MSDynamicRange { parts.first?.video?.dynamicRange ?? .sdr }
    public var hasAtmos: Bool { parts.first?.audio.contains { $0.isAtmos } ?? false }
}

public enum MSMarkerType: String, Codable, Sendable, Hashable { case intro, credits, commercial, chapter }

public struct MSMarker: Codable, Sendable, Hashable {
    public var type: MSMarkerType
    public var start: TimeInterval
    public var end: TimeInterval
    public var title: String?
    public init(type: MSMarkerType, start: TimeInterval, end: TimeInterval, title: String? = nil) {
        self.type = type; self.start = start; self.end = end; self.title = title
    }
}

public struct MSPerson: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var role: String?           // character, or "Director"
    public var thumb: String?
    public init(id: String, name: String, role: String? = nil, thumb: String? = nil) { self.id = id; self.name = name; self.role = role; self.thumb = thumb }
}

/// A library item: movie, show, season, episode, artist, album, track, collection or playlist.
public struct MSItem: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable { case movie, show, season, episode, artist, album, track, collection, playlist, video, other }

    public var id: String
    public var kind: Kind
    public var title: String
    public var sortTitle: String?
    public var originalTitle: String?
    public var year: Int?
    public var summary: String?
    public var tagline: String?
    public var contentRating: String?
    public var audienceRating: Double?     // 0–10
    public var criticRating: Double?       // 0–10
    public var userRating: Double?         // 0–10
    public var duration: TimeInterval?
    public var addedAt: Date?
    public var releaseDate: Date?
    public var genres: [String]
    public var studio: String?
    public var directors: [String]
    public var cast: [MSPerson]
    public var ids: ExternalIDs
    public var thumb: String?              // poster (or episode still)
    public var art: String?                // backdrop
    public var logo: String?               // clear logo
    public var resumePosition: TimeInterval? // seconds already watched (in-progress)
    public var viewCount: Int
    public var lastViewedAt: Date?
    public var childCount: Int?            // seasons / albums
    public var leafCount: Int?             // episodes / tracks
    public var viewedLeafCount: Int?
    public var index: Int?                 // episode / track number, season number for seasons
    public var parentIndex: Int?           // season number for episodes, disc for tracks
    public var parentID: String?
    public var parentTitle: String?
    public var grandparentID: String?
    public var grandparentTitle: String?
    public var grandparentThumb: String?
    public var grandparentArt: String?
    public var libraryID: String?
    public var media: [MSMedia]
    public var markers: [MSMarker]
    public var chapters: [MSMarker]

    public init(id: String, kind: Kind, title: String, sortTitle: String? = nil, originalTitle: String? = nil, year: Int? = nil,
                summary: String? = nil, tagline: String? = nil, contentRating: String? = nil, audienceRating: Double? = nil,
                criticRating: Double? = nil, userRating: Double? = nil, duration: TimeInterval? = nil, addedAt: Date? = nil,
                releaseDate: Date? = nil, genres: [String] = [], studio: String? = nil, directors: [String] = [], cast: [MSPerson] = [],
                ids: ExternalIDs = .init(), thumb: String? = nil, art: String? = nil, logo: String? = nil, resumePosition: TimeInterval? = nil,
                viewCount: Int = 0, lastViewedAt: Date? = nil, childCount: Int? = nil, leafCount: Int? = nil, viewedLeafCount: Int? = nil,
                index: Int? = nil, parentIndex: Int? = nil, parentID: String? = nil, parentTitle: String? = nil, grandparentID: String? = nil,
                grandparentTitle: String? = nil, grandparentThumb: String? = nil, grandparentArt: String? = nil, libraryID: String? = nil,
                media: [MSMedia] = [], markers: [MSMarker] = [], chapters: [MSMarker] = []) {
        self.id = id; self.kind = kind; self.title = title; self.sortTitle = sortTitle; self.originalTitle = originalTitle; self.year = year
        self.summary = summary; self.tagline = tagline; self.contentRating = contentRating; self.audienceRating = audienceRating
        self.criticRating = criticRating; self.userRating = userRating; self.duration = duration; self.addedAt = addedAt
        self.releaseDate = releaseDate; self.genres = genres; self.studio = studio; self.directors = directors; self.cast = cast
        self.ids = ids; self.thumb = thumb; self.art = art; self.logo = logo; self.resumePosition = resumePosition; self.viewCount = viewCount
        self.lastViewedAt = lastViewedAt; self.childCount = childCount; self.leafCount = leafCount; self.viewedLeafCount = viewedLeafCount
        self.index = index; self.parentIndex = parentIndex; self.parentID = parentID; self.parentTitle = parentTitle
        self.grandparentID = grandparentID; self.grandparentTitle = grandparentTitle; self.grandparentThumb = grandparentThumb
        self.grandparentArt = grandparentArt; self.libraryID = libraryID; self.media = media; self.markers = markers; self.chapters = chapters
    }

    public var isWatched: Bool {
        if let leaf = leafCount, leaf > 0 { return (viewedLeafCount ?? 0) >= leaf }
        return viewCount > 0
    }
    /// 0…1 progress for in-progress playback, or watched fraction of a show.
    public var progress: Double? {
        if let r = resumePosition, let d = duration, d > 0, r > 0 { return min(1, r / d) }
        if let leaf = leafCount, leaf > 0, let v = viewedLeafCount, v > 0, v < leaf { return Double(v) / Double(leaf) }
        return nil
    }
    /// "S01E03"
    public var episodeCode: String? {
        guard kind == .episode, let s = parentIndex, let e = index else { return nil }
        return String(format: "S%02dE%02d", s, e)
    }
    public var mediaType: MediaType? {
        switch kind {
        case .movie, .video: .movie
        case .show: .show
        case .season: .season
        case .episode: .episode
        case .artist: .artist
        case .album: .album
        case .track: .track
        default: nil
        }
    }
}

public struct MSHub: Codable, Sendable, Hashable, Identifiable {
    public enum Style: String, Codable, Sendable, Hashable { case continueWatching, upNext, recentlyAdded, other }
    public var id: String
    public var title: String
    public var style: Style
    public var libraryID: String?
    public var items: [MSItem]
    public init(id: String, title: String, style: Style, libraryID: String? = nil, items: [MSItem]) {
        self.id = id; self.title = title; self.style = style; self.libraryID = libraryID; self.items = items
    }
}

public struct MSPage: Sendable, Hashable {
    public var items: [MSItem]
    public var total: Int
    public var offset: Int
    public init(items: [MSItem], total: Int, offset: Int) { self.items = items; self.total = total; self.offset = offset }
}

/// Library query: filters understood by every media server (unsupported ones are applied client-side).
public struct MSQuery: Sendable, Hashable {
    public enum Sort: String, Sendable, Hashable, CaseIterable { case title, added, released, rating, lastViewed, duration, random }
    public var sort: Sort = .title
    public var ascending = true
    public var unwatchedOnly = false
    public var inProgressOnly = false
    public var genre: String?
    public var year: Int?
    public var decade: Int?
    public var resolution: String?      // "4k", "1080"
    public var hdrOnly = false
    public var search: String?
    /// In a music library: which level to list (servers default to artists or albums).
    public enum MusicLevel: String, Sendable, Hashable { case artists, albums, tracks }
    public var musicLevel: MusicLevel?
    public var offset = 0
    public var limit = 120
    public init() {}
}

public struct MSUser: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var thumb: String?
    public var isAdmin: Bool
    public var requiresPIN: Bool
    public init(id: String, name: String, thumb: String? = nil, isAdmin: Bool = false, requiresPIN: Bool = false) {
        self.id = id; self.name = name; self.thumb = thumb; self.isAdmin = isAdmin; self.requiresPIN = requiresPIN
    }
}

public struct MSSession: Codable, Sendable, Hashable, Identifiable {
    /// The server's session id (Plex `Session.id`, Jellyfin session `Id`): what `stopSession` needs.
    public var id: String
    public var user: String
    /// Avatar: an image path for `imageURL`, or an absolute URL (plex.tv avatars).
    public var userThumb: String?
    public var player: String           // player name ("Living Room TV")
    public var device: String?          // product / platform ("Plex for Apple TV · tvOS")
    public var item: MSItem
    public var state: String            // playing, paused, buffering
    public var position: TimeInterval
    public var decision: String         // directplay, copy (direct stream), transcode
    public var bandwidthKbps: Int?
    /// Per-part decisions ("directplay", "copy", "transcode"), when the server tells.
    public var videoDecision: String?
    public var audioDecision: String?
    public var containerDecision: String?
    /// Why the server converts ("Video codec not supported", "hevc → h264"…).
    public var transcodeReasons: [String]
    public var isLocal: Bool?

    public init(id: String, user: String, userThumb: String? = nil, player: String, device: String? = nil, item: MSItem, state: String,
                position: TimeInterval, decision: String, bandwidthKbps: Int? = nil, videoDecision: String? = nil,
                audioDecision: String? = nil, containerDecision: String? = nil, transcodeReasons: [String] = [], isLocal: Bool? = nil) {
        self.id = id; self.user = user; self.userThumb = userThumb; self.player = player; self.device = device; self.item = item
        self.state = state; self.position = position; self.decision = decision; self.bandwidthKbps = bandwidthKbps
        self.videoDecision = videoDecision; self.audioDecision = audioDecision; self.containerDecision = containerDecision
        self.transcodeReasons = transcodeReasons; self.isLocal = isLocal
    }

    public var isPaused: Bool { state == "paused" }
    public var isTranscoding: Bool { decision == "transcode" }
    /// 0…1 when the item's length is known.
    public var progress: Double? {
        guard let d = item.duration ?? item.media.first?.duration, d > 0 else { return nil }
        return min(1, max(0, position / d))
    }
}

/// One play in the signed-in user's watch history.
public struct MSHistoryEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var item: MSItem
    public var viewedAt: Date
    public var device: String?
    public init(id: String, item: MSItem, viewedAt: Date, device: String? = nil) {
        self.id = id; self.item = item; self.viewedAt = viewedAt; self.device = device
    }
}

/// Errors shared by media-server providers.
public enum MediaServerError: LocalizedError, Sendable, Equatable {
    case unsupported(String)
    public var errorDescription: String? {
        switch self { case .unsupported(let what): "This server doesn't support \(what)." }
    }
}

/// Playback state reported to the server (timeline / progress).
public enum MSPlaybackState: String, Sendable { case playing, paused, stopped, buffering }

/// What the client can decode natively (sent to the server so it never transcodes needlessly).
public struct MSClientCapabilities: Sendable, Hashable {
    public var videoCodecs: [String] = ["h264", "hevc"]
    public var audioCodecs: [String] = ["aac", "ac3", "eac3", "alac", "flac", "mp3", "opus"]
    public var containers: [String] = ["mp4", "mov", "m4v"]
    public var subtitleFormats: [String] = ["srt", "webvtt", "mov_text", "tx3g"]
    public var maxWidth = 3840
    public var maxHeight = 2160
    public var supportsHDR = true
    public var supportsDolbyVision = true
    public var maxAudioChannels = 8
    public init() {}
}

/// How the player should load a given item.
public enum MSPlaybackURL: Sendable, Hashable {
    /// Original file, playable as-is (path A/C).
    case direct(URL)
    /// Server-remuxed (or transcoded) HLS stream (path B / fallback).
    /// `timeline` tells whether the playlist's clock starts at the requested offset or at 0 (whole file).
    case hls(URL, sessionID: String, timeline: MSHLSTimeline = .startsAtOffset)
}

public enum MSHLSTimeline: Sendable, Hashable {
    /// Playlist time 0 is the requested `startAt` (Jellyfin/Emby style): add the offset to the player clock.
    case startsAtOffset
    /// Playlist covers the whole file (Plex, Jellyfin, Emby): player time is media time, so the player seeks to `startAt`.
    case wholeFile
}

public struct MSStreamOptions: Sendable, Hashable {
    public var mediaID: String?
    public var audioStreamID: String?
    public var subtitleStreamID: String?
    /// Burn image subtitles into the video (forces a transcode).
    public var burnSubtitles = false
    /// Allow re-encoding video (otherwise only remux / audio conversion).
    public var allowVideoTranscode = false
    public var maxBitrateKbps: Int?
    public var startAt: TimeInterval = 0
    public init() {}
}

public enum MSEvent: Sendable, Hashable {
    case libraryUpdated(libraryID: String?)
    case itemUpdated(id: String)
    case itemAdded(id: String)
    case itemRemoved(id: String)
    case playbackProgress(itemID: String, position: TimeInterval)
    case sessionsChanged
}

/// Contract implemented by Plex, Jellyfin and Emby providers.
public extension MediaServerProvider {
    func lyrics(for track: MSItem) async -> String? { nil }
    func stopSession(_ session: MSSession, reason: String) async throws { throw MediaServerError.unsupported("stopping playback") }
    func history(limit: Int) async throws -> [MSHistoryEntry] { throw MediaServerError.unsupported("watch history") }
}

public protocol MediaServerProvider: AnyObject, Sendable {
    var config: ServiceConfig { get }

    // Server
    func serverInfo() async throws -> ConnectionInfo
    func libraries() async throws -> [MSLibrary]
    func users() async throws -> [MSUser]

    // Browsing
    func homeHubs() async throws -> [MSHub]
    func items(in libraryID: String, query: MSQuery) async throws -> MSPage
    func item(_ id: String) async throws -> MSItem
    func children(of id: String) async throws -> [MSItem]
    func search(_ text: String, limit: Int) async throws -> [MSItem]
    func related(to id: String) async throws -> [MSItem]
    func extras(of id: String) async throws -> [MSItem]
    func collections(in libraryID: String) async throws -> [MSItem]
    func playlists() async throws -> [MSItem]
    func genres(in libraryID: String) async throws -> [String]
    func personItems(_ personID: String) async throws -> [MSItem]

    // Watch state
    func setWatched(_ id: String, watched: Bool) async throws
    func setRating(_ id: String, rating: Double?) async throws
    func setStreams(partID: String, itemID: String, audioStreamID: String?, subtitleStreamID: String?) async throws

    // Playback
    func playbackURL(for item: MSItem, options: MSStreamOptions, capabilities: MSClientCapabilities) async throws -> MSPlaybackURL
    func subtitleURL(_ stream: MSStream, item: MSItem) -> URL?
    func trickplayURL(for item: MSItem) -> URL?
    func reportProgress(item: MSItem, state: MSPlaybackState, position: TimeInterval, sessionID: String) async throws
    func stopTranscode(sessionID: String) async

    // Music
    /// The song's lyrics stored on the server (LRC or plain text), when it has some.
    func lyrics(for track: MSItem) async -> String?

    // Images
    func imageURL(_ path: String?, width: Int, height: Int?) -> URL?

    // Administration
    func sessions() async throws -> [MSSession]
    /// Stops someone's playback, showing `reason` on their screen when the server can (empty: no message).
    func stopSession(_ session: MSSession, reason: String) async throws
    /// The signed-in user's plays, most recent first.
    func history(limit: Int) async throws -> [MSHistoryEntry]
    func refreshMetadata(_ id: String) async throws
    func scanLibrary(_ libraryID: String) async throws

    // Real time
    func events() -> AsyncStream<MSEvent>
}
