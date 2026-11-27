import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// Media-server provider for Jellyfin and Emby (one implementation, parameterized by `flavor`).
///
/// The config must hold a sign-in token (`ServiceConfig.token`) and, ideally, the user id (`ServiceConfig.userID`);
/// obtain both with `JellyfinAuth.authenticate` or `JellyfinAuth.quickConnect`. When `userID` is empty it is
/// resolved once through `/Users/Me`.
public final class JellyfinProvider: MediaServerProvider, Sendable {
    public let config: ServiceConfig
    public let flavor: JellyfinFlavor
    let http: HTTPClient
    let prefix: String
    var deviceID: String { config.id.uuidString }

    private struct PlaySession: Sendable {
        var itemID: String
        var mediaSourceID: String
        var playMethod: String
        var audioIndex: Int?
        var subtitleIndex: Int?
        var started = false
    }

    private struct State: Sendable {
        var userID: String?
        /// Keyed by PlaySessionId (and by item id → latest PlaySessionId).
        var sessions: [String: PlaySession] = [:]
        var latestSessionForItem: [String: String] = [:]
        /// Trickplay widths seen in item details.
        var trickplayWidth: [String: Int] = [:]
        /// Library types from the last `libraries()` call.
        var libraryTypes: [String: MSLibraryType] = [:]
    }
    private let state: Mutex<State>

    /// Common `Fields=` for listings.
    static let listFields = "ProviderIds,Overview,Genres,DateCreated,MediaSources,UserData,ChildCount,RecursiveItemCount,"
        + "PrimaryImageAspectRatio,Studios,Taglines,SortName,OriginalTitle,ParentId,Path"
    static let lightFields = "ProviderIds,Overview,Genres,DateCreated,UserData,ChildCount,RecursiveItemCount,PrimaryImageAspectRatio,SortName"

    public init(config: ServiceConfig, flavor: JellyfinFlavor? = nil) {
        self.config = config
        let f = flavor ?? JellyfinAuth.flavor(of: config)
        self.flavor = f
        self.prefix = JellyfinAuth.pathPrefix(flavor: f, config: config)
        self.http = HTTPClient(config: config, authHeaders: JellyfinAuth.headers(flavor: f, deviceID: config.id.uuidString,
                                                                                  token: config.token, userID: config.userID))
        self.state = Mutex(State(userID: config.userID.isEmpty ? nil : config.userID))
    }

    // MARK: Plumbing

    func path(_ p: String) -> String { prefix + p }

    func get<T: Decodable>(_ t: T.Type, _ p: String, _ q: [(String, String)] = []) async throws -> T {
        try await http.decode(T.self, .get, path(p), query: q)
    }

    @discardableResult
    func send(_ method: HTTPMethod, _ p: String, _ q: [(String, String)] = [], body: JSONValue? = nil) async throws -> Data {
        try await http.send(method, path(p), query: q, body: body.map { try .encode($0) } ?? .none).0
    }

    /// Absolute URL with the token in the query (for players, sockets and downloads that cannot send headers).
    func authorizedURL(_ p: String, _ q: [(String, String)] = []) -> URL? {
        try? http.url(path: path(p), query: q + [(flavor.tokenQueryName, config.token)])
    }

    func uid() async throws -> String {
        if let id = state.withLock({ $0.userID }) { return id }
        guard !config.token.isEmpty else { throw JellyfinError.notSignedIn }
        let me = try await get(JFUser.self, "/Users/Me")
        state.withLock { $0.userID = me.Id }
        return me.Id
    }

    func query<T: Decodable & Sendable>(_ p: String, _ q: [(String, String)]) async throws -> JFQueryResult<T> {
        try await get(JFQueryResult<T>.self, p, q)
    }

    func userItems(_ q: [(String, String)], libraryID: String? = nil) async throws -> [MSItem] {
        let r: JFQueryResult<JFItem> = try await query("/Users/\(try await uid())/Items", q)
        return (r.Items ?? []).map { JellyfinMapper.item($0, libraryID: libraryID) }
    }

    // MARK: Server

    public func serverInfo() async throws -> ConnectionInfo {
        let user = try await get(JFUser.self, "/Users/Me")
        state.withLock { $0.userID = $0.userID ?? user.Id }
        let info: JFSystemInfo
        do { info = try await get(JFSystemInfo.self, "/System/Info") }
        catch APIError.unauthorized {
            // Non-admin users may not read the full system info.
            let pub = try await get(JFPublicSystemInfo.self, "/System/Info/Public")
            info = JFSystemInfo(ServerName: pub.ServerName, Version: pub.Version, ProductName: pub.ProductName, Id: pub.Id)
        }
        let detail = [info.ServerName, user.Name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return ConnectionInfo(product: flavor.productName, version: info.Version ?? "", detail: detail.isEmpty ? nil : detail)
    }

    public func libraries() async throws -> [MSLibrary] {
        let r: JFQueryResult<JFItem> = try await query("/Users/\(try await uid())/Views", [])
        let libs = (r.Items ?? []).map(JellyfinMapper.library)
        state.withLock { s in for l in libs { s.libraryTypes[l.id] = l.type } }
        return libs
    }

    public func users() async throws -> [MSUser] {
        do { return try await get([JFUser].self, "/Users").map(JellyfinMapper.user) }
        catch APIError.unauthorized { return try await get([JFUser].self, "/Users/Public").map(JellyfinMapper.user) }
    }

    // MARK: Browsing

    public func homeHubs() async throws -> [MSHub] {
        let user = try await uid()
        async let resumeR: JFQueryResult<JFItem> = query("/Users/\(user)/Items/Resume",
            [("Limit", "24"), ("MediaTypes", "Video"), ("Fields", Self.lightFields), ("EnableTotalRecordCount", "false")])
        async let nextUpR: JFQueryResult<JFItem> = query("/Shows/NextUp",
            [("UserId", user), ("Limit", "24"), ("Fields", Self.lightFields), ("EnableTotalRecordCount", "false")])
        let libs = try await libraries()
        var hubs: [MSHub] = []
        if let resume = try? await resumeR.Items, !resume.isEmpty {
            hubs.append(MSHub(id: "resume", title: "Continue Watching", style: .continueWatching, items: resume.map { JellyfinMapper.item($0) }))
        }
        if let next = try? await nextUpR.Items, !next.isEmpty {
            hubs.append(MSHub(id: "nextup", title: "Up Next", style: .upNext, items: next.map { JellyfinMapper.item($0) }))
        }
        let latest = await withTaskGroup(of: (Int, MSHub?).self) { group in
            for (i, lib) in libs.enumerated() where [.movies, .shows, .music, .mixed].contains(lib.type) {
                group.addTask { [self] in
                    let items = try? await get([JFItem].self, "/Users/\(user)/Items/Latest",
                                               [("ParentId", lib.id), ("Limit", "24"), ("Fields", Self.lightFields), ("GroupItems", "true")])
                    guard let items, !items.isEmpty else { return (i, nil) }
                    return (i, MSHub(id: "latest-\(lib.id)", title: "Recently Added in \(lib.title)", style: .recentlyAdded,
                                     libraryID: lib.id, items: items.map { JellyfinMapper.item($0, libraryID: lib.id) }))
                }
            }
            var out: [(Int, MSHub)] = []
            for await (i, h) in group { if let h { out.append((i, h)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return hubs + latest
    }

    static func sortBy(_ s: MSQuery.Sort) -> String {
        switch s {
        case .title: "SortName"
        case .added: "DateCreated,SortName"
        case .released: "PremiereDate,ProductionYear,SortName"
        case .rating: "CommunityRating,SortName"
        case .lastViewed: "DatePlayed,SortName"
        case .duration: "Runtime,SortName"
        case .random: "Random"
        }
    }

    static func includeTypes(_ type: MSLibraryType?) -> String {
        switch type {
        case .movies: "Movie"
        case .shows: "Series"
        case .music: "MusicAlbum"
        case .photos: "Photo"
        default: "Movie,Series,MusicAlbum,Video"
        }
    }

    /// Server-side parameters for a library query (resolution / HDR are refined client-side).
    static func itemsQuery(libraryID: String, type: MSLibraryType?, query q: MSQuery) -> [(String, String)] {
        var p: [(String, String)] = [
            ("ParentId", libraryID), ("Recursive", "true"), ("IncludeItemTypes", type == .music && q.musicLevel != nil
                ? (q.musicLevel == .artists ? "MusicArtist" : q.musicLevel == .albums ? "MusicAlbum" : "Audio") : includeTypes(type)),
            ("Fields", listFields), ("SortBy", sortBy(q.sort)), ("SortOrder", q.ascending ? "Ascending" : "Descending"),
            ("StartIndex", String(q.offset)), ("Limit", String(q.limit)), ("EnableTotalRecordCount", "true"),
            ("ImageTypeLimit", "1"), ("EnableImageTypes", "Primary,Backdrop,Logo")
        ]
        var filters: [String] = []
        if q.unwatchedOnly { filters.append("IsUnplayed") }
        if q.inProgressOnly { filters.append("IsResumable") }
        if !filters.isEmpty { p.append(("Filters", filters.joined(separator: ","))) }
        if let g = q.genre, !g.isEmpty { p.append(("Genres", g)) }
        if let y = q.year { p.append(("Years", String(y))) }
        else if let d = q.decade { p.append(("Years", (d..<(d + 10)).map(String.init).joined(separator: ","))) }
        if let s = q.search, !s.isEmpty { p.append(("SearchTerm", s)) }
        if q.resolution?.lowercased().hasPrefix("4k") == true || q.resolution == "2160" { p.append(("Is4K", "true")) }
        if q.hdrOnly, type != .shows { p.append(("VideoTypes", "VideoFile")) }
        return p
    }

    /// Client-side refinement for filters the server cannot express.
    static func matches(_ item: MSItem, _ q: MSQuery) -> Bool {
        guard !item.media.isEmpty else { return true } // shows / albums carry no media in listings
        if q.hdrOnly, !item.media.contains(where: { $0.dynamicRange != .sdr }) { return false }
        if let r = q.resolution?.lowercased(), !r.isEmpty {
            let want: String = r.hasPrefix("4k") || r == "2160" ? "4K" : r.hasPrefix("1080") ? "1080p" : r.hasPrefix("720") ? "720p" : "SD"
            if !item.media.contains(where: { $0.resolutionLabel == want }) { return false }
        }
        return true
    }

    func libraryType(_ id: String) async -> MSLibraryType? {
        if let t = state.withLock({ $0.libraryTypes[id] }) { return t }
        return try? await libraries().first { $0.id == id }?.type
    }

    public func items(in libraryID: String, query q: MSQuery) async throws -> MSPage {
        let user = try await uid()
        let type = await libraryType(libraryID)
        let r: JFQueryResult<JFItem> = try await query("/Users/\(user)/Items", Self.itemsQuery(libraryID: libraryID, type: type, query: q))
        let all = (r.Items ?? []).map { JellyfinMapper.item($0, libraryID: libraryID) }
        let kept = all.filter { Self.matches($0, q) }
        let total = (r.TotalRecordCount ?? all.count) - (all.count - kept.count)
        return MSPage(items: kept, total: max(total, kept.count), offset: q.offset)
    }

    func rawItem(_ id: String) async throws -> JFItem {
        try await get(JFItem.self, "/Users/\(try await uid())/Items/\(id)")
    }

    public func item(_ id: String) async throws -> MSItem {
        let j = try await rawItem(id)
        var segments: [JFMediaSegment] = []
        let k = JellyfinMapper.kind(j.Type)
        if flavor == .jellyfin, [.movie, .episode, .video].contains(k) {
            // Jellyfin 10.10+; older servers answer 404 and simply have no markers.
            let r: JFQueryResult<JFMediaSegment>? = try? await query("/MediaSegments/\(id)", [])
            segments = r?.Items ?? []
        }
        if let widths = j.Trickplay?.values.first?.keys.compactMap({ Int($0) }), let w = widths.min() {
            state.withLock { $0.trickplayWidth[id] = w }
        }
        return JellyfinMapper.item(j, segments: segments)
    }

    /// Jellyfin 10.9+ (`/Audio/{id}/Lyrics`): lines with start ticks, returned as LRC.
    public func lyrics(for track: MSItem) async -> String? {
        guard let data = try? await send(.get, "/Audio/\(track.id)/Lyrics"),
              let j = try? HTTPClient.decode(JSONValue.self, from: data, path: "Lyrics"),
              let lines = j["Lyrics"]?.arrayValue, !lines.isEmpty else { return nil }
        return lines.map { l in
            let text = l["Text"]?.stringValue ?? ""
            guard let ticks = l["Start"]?.doubleValue else { return text }
            let t = ticks / 10_000_000
            return String(format: "[%02d:%05.2f]", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) + text
        }.joined(separator: "\n")
    }

    public func children(of id: String) async throws -> [MSItem] {
        let user = try await uid()
        let parent = try await rawItem(id)
        switch parent.Type {
        case "Series":
            let r: JFQueryResult<JFItem> = try await query("/Shows/\(id)/Seasons", [("UserId", user), ("Fields", Self.lightFields)])
            return (r.Items ?? []).map { JellyfinMapper.item($0) }
        case "Season":
            let series = parent.SeriesId ?? parent.ParentId ?? id
            let r: JFQueryResult<JFItem> = try await query("/Shows/\(series)/Episodes",
                [("SeasonId", id), ("UserId", user), ("Fields", Self.listFields)])
            return (r.Items ?? []).map { JellyfinMapper.item($0) }
        case "MusicAlbum":
            return try await userItems([("ParentId", id), ("SortBy", "ParentIndexNumber,IndexNumber,SortName"),
                                        ("Fields", Self.listFields)])
        case "MusicArtist":
            return try await userItems([("ArtistIds", id), ("Recursive", "true"), ("IncludeItemTypes", "MusicAlbum"),
                                        ("SortBy", "ProductionYear,SortName"), ("Fields", Self.lightFields)])
        case "Playlist":
            let r: JFQueryResult<JFItem> = try await query("/Playlists/\(id)/Items", [("UserId", user), ("Fields", Self.listFields)])
            return (r.Items ?? []).map { JellyfinMapper.item($0) }
        default:
            return try await userItems([("ParentId", id), ("SortBy", "SortName"), ("Fields", Self.listFields)])
        }
    }

    public func search(_ text: String, limit: Int) async throws -> [MSItem] {
        let user = try await uid()
        let r: JFQueryResult<JFItem> = try await query("/Items", [
            ("SearchTerm", text), ("UserId", user), ("Recursive", "true"), ("Limit", String(limit)),
            ("IncludeItemTypes", "Movie,Series,Episode,MusicAlbum,MusicArtist,Audio,BoxSet"), ("Fields", Self.lightFields)
        ])
        return (r.Items ?? []).map { JellyfinMapper.item($0) }
    }

    public func related(to id: String) async throws -> [MSItem] {
        let r: JFQueryResult<JFItem> = try await query("/Items/\(id)/Similar",
            [("UserId", try await uid()), ("Limit", "20"), ("Fields", Self.lightFields)])
        return (r.Items ?? []).map { JellyfinMapper.item($0) }
    }

    public func extras(of id: String) async throws -> [MSItem] {
        try await get([JFItem].self, "/Users/\(try await uid())/Items/\(id)/SpecialFeatures").map { JellyfinMapper.item($0) }
    }

    /// Collections (BoxSets) containing items of the library. Jellyfin does not attach BoxSets to libraries, so when
    /// none are found under the library this falls back to every collection the user can see.
    public func collections(in libraryID: String) async throws -> [MSItem] {
        let base: [(String, String)] = [("Recursive", "true"), ("IncludeItemTypes", "BoxSet"), ("SortBy", "SortName"), ("Fields", Self.lightFields)]
        let scoped = try await userItems(base + [("ParentId", libraryID)], libraryID: libraryID)
        return scoped.isEmpty ? try await userItems(base) : scoped
    }

    public func playlists() async throws -> [MSItem] {
        try await userItems([("Recursive", "true"), ("IncludeItemTypes", "Playlist"), ("SortBy", "SortName"), ("Fields", Self.lightFields)])
    }

    public func genres(in libraryID: String) async throws -> [String] {
        let user = try await uid()
        let isMusic = await libraryType(libraryID) == .music
        let r: JFQueryResult<JFItem> = try await query(isMusic ? "/MusicGenres" : "/Genres",
            [("ParentId", libraryID), ("UserId", user), ("SortBy", "SortName")])
        return (r.Items ?? []).compactMap(\.Name)
    }

    public func personItems(_ personID: String) async throws -> [MSItem] {
        try await userItems([("PersonIds", personID), ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series,Episode"),
                             ("SortBy", "PremiereDate,SortName"), ("SortOrder", "Descending"), ("Fields", Self.lightFields)])
    }

    // MARK: Watch state

    public func setWatched(_ id: String, watched: Bool) async throws {
        try await send(watched ? .post : .delete, "/Users/\(try await uid())/PlayedItems/\(id)")
    }

    /// Jellyfin and Emby have no star ratings per user: a rating ≥ 5/10 marks the item as a favourite and "liked",
    /// lower ratings unfavourite and "dislike", and `nil` clears both.
    public func setRating(_ id: String, rating: Double?) async throws {
        let user = try await uid()
        if let rating {
            let liked = rating >= 5
            try await send(liked ? .post : .delete, "/Users/\(user)/FavoriteItems/\(id)")
            try await send(.post, "/Users/\(user)/Items/\(id)/Rating", [("Likes", liked ? "true" : "false")])
        } else {
            try await send(.delete, "/Users/\(user)/FavoriteItems/\(id)")
            try await send(.delete, "/Users/\(user)/Items/\(id)/Rating")
        }
    }

    /// Jellyfin and Emby keep no server-side per-file track selection (it is chosen per playback through
    /// `PlaybackInfo`). Nothing is stored on the server; the app keeps the preference locally and passes it in
    /// `MSStreamOptions` when playing.
    public func setStreams(partID: String, itemID: String, audioStreamID: String?, subtitleStreamID: String?) async throws {}

    // MARK: Playback

    /// `POST /Items/{id}/PlaybackInfo` with a device profile built from `capabilities`.
    ///
    /// - Direct play → `.direct(/Videos/{id}/stream?static=true&MediaSourceId=…&ApiKey=…)`.
    /// - Otherwise → `.hls(TranscodingUrl, PlaySessionId)`.
    ///
    /// Unlike Plex, Jellyfin/Emby HLS playlists are VOD playlists spanning the **whole** item: `StartTimeTicks` does not
    /// shift the timeline, so a player resuming at `startAt` must seek to `startAt` inside the stream (verified live
    /// against Jellyfin 12.4).
    public func playbackURL(for item: MSItem, options: MSStreamOptions, capabilities: MSClientCapabilities) async throws -> MSPlaybackURL {
        let user = try await uid()
        let mediaSourceID = options.mediaID ?? item.media.first?.id ?? item.id
        let maxBitrate = (options.maxBitrateKbps.map { $0 * 1000 }) ?? 200_000_000
        let audioIndex = options.audioStreamID.flatMap(Int.init)
        var subtitleIndex = options.subtitleStreamID.flatMap(Int.init)
        // Image subtitles are rendered by the lossless engine unless burning is requested; don't let the server burn them.
        if let si = subtitleIndex, !options.burnSubtitles,
           let s = item.media.first(where: { $0.id == mediaSourceID })?.parts.first?.subtitles.first(where: { $0.index == si }),
           s.isImageSubtitle {
            subtitleIndex = nil
        }
        var body: JSONValue = [
            "UserId": .string(user),
            "DeviceProfile": JellyfinDeviceProfile.build(capabilities, maxBitrate: maxBitrate, burnSubtitles: options.burnSubtitles,
                                                         allowVideoTranscode: options.allowVideoTranscode),
            "MaxStreamingBitrate": .number(Double(maxBitrate)),
            "StartTimeTicks": .number(Double(JellyfinMapper.ticks(options.startAt))),
            "MediaSourceId": .string(mediaSourceID),
            "SubtitleStreamIndex": .number(Double(subtitleIndex ?? -1)),
            "EnableDirectPlay": true, "EnableDirectStream": true, "EnableTranscoding": true,
            "AllowVideoStreamCopy": true, "AllowAudioStreamCopy": true, "AutoOpenLiveStream": true
        ]
        if let audioIndex { body["AudioStreamIndex"] = .number(Double(audioIndex)) }
        if !options.allowVideoTranscode { body["EnableVideoTranscoding"] = false }
        let q: [(String, String)] = [("UserId", user)]
        let data = try await send(.post, "/Items/\(item.id)/PlaybackInfo", q, body: body)
        let info = try HTTPClient.decode(JFPlaybackInfoResponse.self, from: data, path: "PlaybackInfo")
        if let err = info.ErrorCode { throw JellyfinError.noPlayableSource(err) }
        guard let source = info.MediaSources?.first(where: { $0.Id == mediaSourceID }) ?? info.MediaSources?.first else {
            throw JellyfinError.noPlayableSource("no media sources")
        }
        let sourceID = source.Id ?? mediaSourceID
        let psid = info.PlaySessionId ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let isAudio = item.kind == .track

        if source.SupportsDirectPlay == true {
            register(psid, PlaySession(itemID: item.id, mediaSourceID: sourceID, playMethod: "DirectPlay",
                                       audioIndex: audioIndex, subtitleIndex: subtitleIndex))
            guard let url = authorizedURL("/\(isAudio ? "Audio" : "Videos")/\(item.id)/stream",
                                          [("static", "true"), ("MediaSourceId", sourceID), ("PlaySessionId", psid), ("DeviceId", deviceID)])
            else { throw APIError.invalidURL(item.id) }
            return .direct(url)
        }
        guard let tu = source.TranscodingUrl, !tu.isEmpty else {
            throw JellyfinError.noPlayableSource("neither direct play nor a transcoding URL")
        }
        let reasons = JellyfinDeviceProfile.transcodeReasons(in: tu)
        if !options.allowVideoTranscode, !options.burnSubtitles {
            let video = reasons.filter { JellyfinDeviceProfile.videoTranscodeReasons.contains($0) }
            if !video.isEmpty { throw JellyfinError.videoTranscodeRequired(reasons: video) }
        }
        register(psid, PlaySession(itemID: item.id, mediaSourceID: sourceID,
                                   playMethod: reasons.isEmpty ? "DirectStream" : "Transcode",
                                   audioIndex: audioIndex, subtitleIndex: subtitleIndex))
        // Jellyfin's master playlist adds an H.264 SDR fallback variant (`AllowVideoStreamCopy=false`) next to the
        // stream-copied one, and AVPlayer may pick it (e.g. on SDR displays), which re-encodes the video. When video
        // transcoding is not allowed, point the player at the stream-copy media playlist itself.
        let pinned = options.allowVideoTranscode ? tu : Self.mediaPlaylist(tu)
        guard let url = absoluteURL(pinned) else { throw APIError.invalidURL(tu) }
        return .hls(url, sessionID: psid, timeline: .wholeFile)
    }

    /// `/videos/{id}/master.m3u8?…` → `/videos/{id}/main.m3u8?…` (same parameters, single variant).
    static func mediaPlaylist(_ transcodingURL: String) -> String {
        guard let r = transcodingURL.range(of: "/master.m3u8", options: .caseInsensitive) else { return transcodingURL }
        return transcodingURL.replacingCharacters(in: r, with: "/main.m3u8")
    }

    private func register(_ psid: String, _ s: PlaySession) {
        state.withLock {
            $0.sessions[psid] = s
            $0.latestSessionForItem[s.itemID] = psid
        }
    }

    /// Resolves a server-relative URL (`/videos/…/master.m3u8?…`) against the base URL, adding the API prefix and
    /// the token when missing.
    func absoluteURL(_ relative: String) -> URL? {
        if relative.lowercased().hasPrefix("http"), let u = URL(string: relative) { return u }
        guard let base = http.baseURL else { return nil }
        var rel = relative.hasPrefix("/") ? relative : "/" + relative
        if !prefix.isEmpty, !rel.lowercased().hasPrefix(prefix.lowercased() + "/") { rel = prefix + rel }
        var s = base.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        s += rel
        let lower = rel.lowercased()
        if !lower.contains("apikey=") && !lower.contains("api_key=") {
            s += (s.contains("?") ? "&" : "?") + flavor.tokenQueryName + "=" + QueryEncoding.encode(config.token)
        }
        return URL(string: s)
    }

    private func mediaSourceID(containing stream: MSStream, in item: MSItem) -> String {
        item.media.first { m in m.parts.contains { $0.streams.contains(stream) } }?.id ?? item.media.first?.id ?? item.id
    }

    public func subtitleURL(_ stream: MSStream, item: MSItem) -> URL? {
        guard stream.type == .subtitle, !stream.isImageSubtitle else { return nil }
        if let delivery = stream.externalURLPath, !delivery.isEmpty { return absoluteURL(delivery) }
        guard let index = stream.index else { return nil }
        let format: String = switch stream.codec {
        case "ass": "ass"
        case "ssa": "ssa"
        case "webvtt", "vtt": "vtt"
        default: "srt"
        }
        let msid = mediaSourceID(containing: stream, in: item)
        return authorizedURL("/Videos/\(item.id)/\(msid)/Subtitles/\(index)/Stream.\(format)")
    }

    /// Always nil for now: the player consumes Plex-style BIF archives, while Jellyfin 10.9+ serves trickplay as
    /// tile sheets (`/Videos/{id}/Trickplay/{width}/tiles.m3u8`, each JPEG holding `TileWidth × TileHeight`
    /// thumbnails every `Interval` ms) and Emby has no built-in equivalent. `trickplayTilesURL(for:)` exposes
    /// the playlist for when the player learns to read tiles.
    public func trickplayURL(for item: MSItem) -> URL? { nil }

    /// Jellyfin trickplay tile playlist for the smallest width the server generated (nil on Emby / unknown).
    public func trickplayTilesURL(for item: MSItem) -> URL? {
        guard flavor == .jellyfin, [.movie, .episode, .video].contains(item.kind),
              let width = state.withLock({ $0.trickplayWidth[item.id] }) else { return nil }
        var q: [(String, String)] = []
        if let m = item.media.first?.id { q.append(("MediaSourceId", m)) }
        return authorizedURL("/Videos/\(item.id)/Trickplay/\(width)/tiles.m3u8", q)
    }

    public func reportProgress(item: MSItem, state playbackState: MSPlaybackState, position: TimeInterval, sessionID: String) async throws {
        let (psid, session) = state.withLock { s -> (String, PlaySession?) in
            if let known = s.sessions[sessionID] { return (sessionID, known) }
            if let latest = s.latestSessionForItem[item.id], let known = s.sessions[latest] { return (latest, known) }
            return (sessionID, nil)
        }
        var body: JSONValue = [
            "ItemId": .string(item.id),
            "MediaSourceId": .string(session?.mediaSourceID ?? item.media.first?.id ?? item.id),
            "PlaySessionId": .string(psid),
            "PositionTicks": .number(Double(JellyfinMapper.ticks(position))),
            "IsPaused": .bool(playbackState == .paused),
            "CanSeek": true,
            "PlayMethod": .string(session?.playMethod ?? "DirectPlay")
        ]
        if let a = session?.audioIndex { body["AudioStreamIndex"] = .number(Double(a)) }
        if let s = session?.subtitleIndex { body["SubtitleStreamIndex"] = .number(Double(s)) }
        let endpoint: String
        switch playbackState {
        case .stopped:
            endpoint = "/Sessions/Playing/Stopped"
            state.withLock {
                $0.sessions[psid] = nil
                if $0.latestSessionForItem[item.id] == psid { $0.latestSessionForItem[item.id] = nil }
            }
        default:
            let first = state.withLock { s -> Bool in
                guard var known = s.sessions[psid] else { return false }
                defer { known.started = true; s.sessions[psid] = known }
                return !known.started
            }
            endpoint = first || session == nil ? "/Sessions/Playing" : "/Sessions/Playing/Progress"
            if endpoint == "/Sessions/Playing/Progress" {
                body["EventName"] = .string(playbackState == .paused ? "Pause" : "TimeUpdate")
            }
        }
        try await send(.post, endpoint, body: body)
    }

    public func stopTranscode(sessionID: String) async {
        _ = try? await send(.delete, "/Videos/ActiveEncodings", [("DeviceId", deviceID), ("PlaySessionId", sessionID)])
    }

    // MARK: Images

    /// Resolves an image path stored in an `MSItem` (`"{id}/Primary?tag=…"`, `"{id}/Backdrop/0?tag=…"`,
    /// `"Users/{id}/Images/Primary?tag=…"`) or an absolute URL.
    public func imageURL(_ path: String?, width: Int, height: Int?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.lowercased().hasPrefix("http") { return URL(string: path) }
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        let route = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var q: [(String, String)] = []
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { q.append((kv[0], kv[1].removingPercentEncoding ?? kv[1])) }
            }
        }
        let full: String
        if route.contains("/Images/") { full = "/" + route }
        else {
            let comps = route.split(separator: "/", maxSplits: 1).map(String.init)
            guard comps.count == 2 else { return nil }
            full = "/Items/\(comps[0])/Images/\(comps[1])"
        }
        if width > 0 { q.append(("maxWidth", String(width))) }
        if let height, height > 0 { q.append(("maxHeight", String(height))) }
        q.append(("quality", "90"))
        return try? http.url(path: self.path(full), query: q)
    }

    // MARK: Administration

    public func sessions() async throws -> [MSSession] {
        try await get([JFSessionInfo].self, "/Sessions", [("ActiveWithinSeconds", "960")]).compactMap(JellyfinMapper.session)
    }

    /// Shows `reason` on the player (`POST /Sessions/{id}/Message`; best effort, some clients ignore messages),
    /// then stops it (`POST /Sessions/{id}/Playing/Stop`).
    public func stopSession(_ session: MSSession, reason: String) async throws {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            _ = try? await send(.post, "/Sessions/\(session.id)/Message",
                                body: .object(["Header": .string(config.name.isEmpty ? flavor.productName : config.name),
                                               "Text": .string(text), "TimeoutMs": .number(10_000)]))
        }
        try await send(.post, "/Sessions/\(session.id)/Playing/Stop")
    }

    /// Played movies, episodes and songs, most recently played first. Jellyfin keeps one date per item
    /// (the last play), so a title watched twice appears once.
    public func history(limit: Int) async throws -> [MSHistoryEntry] {
        var items = try await userItems([("SortBy", "DatePlayed"), ("SortOrder", "Descending"), ("Filters", "IsPlayed"),
                                         ("Recursive", "true"), ("IncludeItemTypes", "Movie,Episode,Audio"), ("Limit", String(limit)),
                                         ("Fields", Self.lightFields), ("EnableTotalRecordCount", "false")])
        // Episodes rarely carry genres: borrow their show's.
        let shows = Array(Set(items.filter { $0.kind == .episode && $0.genres.isEmpty }.compactMap(\.grandparentID)))
        if !shows.isEmpty, let series = try? await userItems([("Ids", shows.joined(separator: ",")), ("Fields", "Genres,ProviderIds")]) {
            let genres = Dictionary(series.map { ($0.id, $0.genres) }, uniquingKeysWith: { a, _ in a })
            for i in items.indices where items[i].genres.isEmpty {
                if let g = items[i].grandparentID.flatMap({ genres[$0] }) { items[i].genres = g }
            }
        }
        return Self.historyEntries(items)
    }

    static func historyEntries(_ items: [MSItem]) -> [MSHistoryEntry] {
        items.compactMap { i in i.lastViewedAt.map { MSHistoryEntry(id: "\(i.id)@\(Int($0.timeIntervalSince1970))", item: i, viewedAt: $0) } }
    }

    public func refreshMetadata(_ id: String) async throws {
        try await send(.post, "/Items/\(id)/Refresh", [("Recursive", "true"), ("MetadataRefreshMode", "FullRefresh"),
                                                       ("ImageRefreshMode", "Default"), ("ReplaceAllMetadata", "false"),
                                                       ("ReplaceAllImages", "false")])
    }

    /// Scans one library (`POST /Items/{id}/Refresh`), or every library when `libraryID` is empty (`POST /Library/Refresh`).
    public func scanLibrary(_ libraryID: String) async throws {
        if libraryID.isEmpty { try await send(.post, "/Library/Refresh") }
        else {
            try await send(.post, "/Items/\(libraryID)/Refresh", [("Recursive", "true"), ("MetadataRefreshMode", "Default"),
                                                                  ("ImageRefreshMode", "Default")])
        }
    }

    // MARK: Real time

    /// WebSocket URL: `/socket` (Jellyfin) or `/embywebsocket` (Emby) with the token and device id.
    func socketURL() -> URL? {
        guard let u = authorizedURL(flavor == .jellyfin ? "/socket" : "/embywebsocket", [("deviceId", deviceID)]),
              var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = c.scheme == "https" ? "wss" : "ws"
        return c.url
    }

    /// Library, user-data and session events from the server WebSocket. Sends keep-alives and reconnects with
    /// exponential backoff (1 s … 60 s) until the stream is cancelled.
    public func events() -> AsyncStream<MSEvent> {
        AsyncStream { continuation in
            let task = Task { [self] in
                var attempt = 0
                while !Task.isCancelled {
                    if await runSocket(continuation, onMessage: { attempt = 0 }) { attempt = 0 }
                    if Task.isCancelled { break }
                    let delay = min(60.0, pow(2.0, Double(attempt)))
                    attempt += 1
                    try? await Task.sleep(for: .seconds(delay))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One socket session; returns when it closes or fails. Returns true when at least one message arrived.
    private func runSocket(_ continuation: AsyncStream<MSEvent>.Continuation, onMessage: () -> Void) async -> Bool {
        guard let url = socketURL() else { return false }
        var req = URLRequest(url: url)
        for (k, v) in JellyfinAuth.headers(flavor: flavor, deviceID: deviceID, token: config.token, userID: config.userID) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        for h in config.customHeaders where !h.name.isEmpty { req.setValue(h.value, forHTTPHeaderField: h.name) }
        let ws = http.session.webSocketTask(with: req)
        ws.resume()
        defer { ws.cancel(with: .goingAway, reason: nil) }
        func sendJSON(_ v: JSONValue) async {
            if let d = try? JSONCoding.encoder.encode(v), let s = String(data: d, encoding: .utf8) { try? await ws.send(.string(s)) }
        }
        // Ask for session updates and keep the connection alive (servers drop idle sockets after ~60 s).
        await sendJSON(["MessageType": "SessionsStart", "Data": "0,5000"])
        let keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                if Task.isCancelled { break }
                await sendJSON(["MessageType": "KeepAlive"])
            }
        }
        defer { keepAlive.cancel() }
        var received = false
        while !Task.isCancelled {
            guard let message = try? await ws.receive() else { break }
            received = true
            onMessage()
            let data: Data
            switch message {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: continue
            }
            for e in JellyfinMapper.events(from: data) { continuation.yield(e) }
        }
        return received
    }
}
