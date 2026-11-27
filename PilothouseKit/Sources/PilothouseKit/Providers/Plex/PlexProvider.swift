import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// Plex Media Server provider for the MediaServer family.
///
/// Uses `ServiceConfig.url`/`fallbackURL` and `ServiceConfig.token` (sent as `X-Plex-Token`; may be empty for an
/// unclaimed server on an allowed network). Every request carries the `X-Plex-*` client identification.
public final class PlexProvider: MediaServerProvider, Sendable {
    public let config: ServiceConfig
    public let client: PlexClientIdentity
    let http: HTTPClient
    /// Ask `/video/:/transcode/universal/decision` before starting an HLS session.
    let preflightDecision: Bool
    private let libraryTypes = Mutex<[String: MSLibraryType]>([:])
    private let partKeys = Mutex<[String: String]>([:])
    private let decisions = Mutex<[String: PlexDecision]>([:])
    private let historyAccount = Mutex<String??>(nil)

    public static let libraryIdentifier = "com.plexapp.plugins.library"

    public init(config: ServiceConfig, client: PlexClientIdentity = .standard, preflightDecision: Bool = true) {
        self.config = config
        self.client = client
        self.preflightDecision = preflightDecision
        var headers = client.headers
        if !config.token.isEmpty { headers["X-Plex-Token"] = config.token }
        http = HTTPClient(config: config, authHeaders: headers)
    }

    var token: String { config.token }

    // MARK: Transport

    func json(_ method: HTTPMethod = .get, _ path: String, query: [(String, String)] = [], headers: [String: String] = [:]) async throws -> JSONValue {
        let (data, _) = try await http.send(method, path, query: query, headers: headers)
        if data.isEmpty { return .null }
        return try HTTPClient.decode(JSONValue.self, from: data, path: path)
    }

    /// Fetches metadata and remembers part keys for direct play.
    func metadata(_ path: String, query: [(String, String)] = []) async throws -> [MSItem] {
        let j = try await json(.get, path, query: query)
        rememberParts(j)
        return PlexMapping.items(j)
    }

    func rememberParts(_ j: JSONValue) {
        let keys = PlexMapping.partKeys(j)
        if !keys.isEmpty { partKeys.withLock { $0.merge(keys) { $1 } } }
    }

    /// Absolute URL on the active server with the token as a query item (for AVPlayer, image loaders…).
    func tokenURL(_ path: String, query: [(String, String)] = []) -> URL? {
        var q = query
        if !token.isEmpty { q.append(("X-Plex-Token", token)) }
        return try? http.url(path: path, query: q)
    }

    // MARK: Discovery

    /// True when `host:port` answers `/identity` with a Plex `MediaContainer` carrying a `machineIdentifier`
    /// (no authentication needed).
    public static func fingerprint(host: String, port: Int, timeout: TimeInterval = 3) async -> Bool {
        for scheme in ["http", "https"] {
            guard let url = URL(string: "\(scheme)://\(host):\(port)/identity") else { continue }
            var req = URLRequest(url: url, timeoutInterval: timeout)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = timeout
            let session = scheme == "https"
                ? URLSession(configuration: cfg, delegate: InsecureTrustDelegate(), delegateQueue: nil)
                : URLSession(configuration: cfg)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            if let j = try? JSONCoding.decoder.decode(JSONValue.self, from: data),
               let id = PlexMapping.container(j)["machineIdentifier"]?.stringValue, !id.isEmpty { return true }
            // Older servers ignore Accept and answer XML.
            let body = String(decoding: data, as: UTF8.self)
            if body.contains("<MediaContainer"), body.contains("machineIdentifier=\""), !body.contains("machineIdentifier=\"\"") { return true }
        }
        return false
    }

    // MARK: Server

    public func serverInfo() async throws -> ConnectionInfo {
        let c = PlexMapping.container(try await json(.get, "/"))
        guard let version = c["version"]?.stringValue else { throw APIError.decoding("/: not a Plex Media Server") }
        return ConnectionInfo(product: "Plex Media Server", version: version, detail: c["friendlyName"]?.stringValue)
    }

    /// Machine identifier of the server (stable across addresses).
    public func machineIdentifier() async throws -> String {
        let c = PlexMapping.container(try await json(.get, "/identity"))
        guard let id = c["machineIdentifier"]?.stringValue else { throw APIError.decoding("/identity: no machineIdentifier") }
        return id
    }

    public func libraries() async throws -> [MSLibrary] {
        var libs = PlexMapping.libraries(try await json(.get, "/library/sections"))
        libraryTypes.withLock { map in for l in libs { map[l.id] = l.type } }
        // Item counts: one cheap request per library (size 0, totalSize only).
        let counts = await withTaskGroup(of: (String, Int?).self) { group in
            for l in libs {
                group.addTask { [self] in
                    var q: [(String, String)] = [("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", "0")]
                    if let t = PlexMapping.plexTypeNumber(for: l.type) { q.append(("type", String(t))) }
                    let c = try? await json(.get, "/library/sections/\(l.id)/all", query: q)
                    return (l.id, c.flatMap { PlexMapping.container($0)["totalSize"]?.intValue })
                }
            }
            var out: [String: Int] = [:]
            for await (id, n) in group { if let n { out[id] = n } }
            return out
        }
        for i in libs.indices { libs[i].itemCount = counts[libs[i].id] }
        return libs
    }

    /// Plex Home users when signed in with a plex.tv token, else the server's local accounts.
    public func users() async throws -> [MSUser] {
        if !token.isEmpty, let home = try? await PlexAuth(client: client).homeUsers(token: token), !home.isEmpty {
            return home.map(\.msUser)
        }
        let c = PlexMapping.container(try await json(.get, "/accounts"))
        return (c["Account"]?.arrayValue ?? []).compactMap { a in
            guard let id = a["id"]?.stringValue, id != "0" else { return nil }
            return MSUser(id: id, name: a["name"]?.stringValue ?? "", thumb: a["thumb"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                          isAdmin: id == "1", requiresPIN: false)
        }
    }

    // MARK: Browsing

    /// Continue Watching, On Deck (up next), then "Recently Added in <library>" for every movie, show and music
    /// library, then the server's other home hubs (playlists…).
    public func homeHubs() async throws -> [MSHub] {
        let hubQuery: [(String, String)] = [("includeGuids", "1"), ("count", "24")]
        async let homeJSON = json(.get, "/hubs", query: hubQuery)
        async let continueJSON = try? json(.get, "/hubs/continueWatching", query: hubQuery)
        async let sections = try? json(.get, "/library/sections")
        let home = try await homeJSON
        rememberParts(home)
        var hubs = PlexMapping.hubs(home)
        if let cw = await continueJSON {
            let fresh = PlexMapping.hubs(cw).filter { !$0.items.isEmpty }
            if !fresh.isEmpty {
                hubs.removeAll { $0.style == .continueWatching }
                hubs.insert(contentsOf: fresh, at: 0)
            }
        }
        // Up Next: fall back to the classic On Deck list when the home hubs have none.
        if !hubs.contains(where: { $0.style == .upNext && !$0.items.isEmpty }),
           let deck = try? await metadata("/library/onDeck", query: [("includeGuids", "1")]), !deck.isEmpty {
            hubs.removeAll { $0.style == .upNext }
            let at = hubs.firstIndex { $0.style != .continueWatching } ?? hubs.endIndex
            hubs.insert(MSHub(id: "ondeck", title: "On Deck", style: .upNext, items: deck), at: at)
        }
        // Recently added per library (the home hubs only group them per media type).
        let wanted = (await sections).map(PlexMapping.libraries)?.filter { [.movies, .shows, .music].contains($0.type) } ?? []
        let perLibrary = await withTaskGroup(of: (Int, [MSHub]).self) { group in
            for (i, lib) in wanted.enumerated() {
                group.addTask { [self] in
                    guard let j = try? await json(.get, "/hubs/sections/\(lib.id)", query: hubQuery) else { return (i, []) }
                    rememberParts(j)
                    let recent = PlexMapping.hubs(j).filter { $0.style == .recentlyAdded }.map { h in
                        var h = h; h.libraryID = lib.id; return h
                    }
                    return (i, recent)
                }
            }
            var out: [(Int, [MSHub])] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        if perLibrary.contains(where: { !$0.items.isEmpty }) {
            hubs.removeAll { $0.style == .recentlyAdded }
            let at = hubs.firstIndex { $0.style == .other } ?? hubs.endIndex
            hubs.insert(contentsOf: perLibrary, at: at)
        }
        return hubs.filter { !$0.items.isEmpty }
    }

    func libraryType(_ id: String) async -> MSLibraryType? {
        if let t = libraryTypes.withLock({ $0[id] }) { return t }
        guard let j = try? await json(.get, "/library/sections") else { return nil }
        let libs = PlexMapping.libraries(j)
        libraryTypes.withLock { map in for l in libs { map[l.id] = l.type } }
        return libraryTypes.withLock { $0[id] }
    }

    static func sortKey(_ s: MSQuery.Sort) -> String {
        switch s {
        case .title: "titleSort"
        case .added: "addedAt"
        case .released: "originallyAvailableAt"
        case .rating: "rating"
        case .lastViewed: "lastViewedAt"
        case .duration: "duration"
        case .random: "random"
        }
    }

    /// Query items of `/library/sections/{id}/all` for `query` (genre must already be resolved to its Plex key).
    static func itemsQuery(_ query: MSQuery, libraryType: MSLibraryType?, genreKey: String?) -> [(String, String)] {
        var q: [(String, String)] = [("includeGuids", "1")]
        if libraryType == .music, let level = query.musicLevel {
            q.append(("type", level == .artists ? "8" : level == .albums ? "9" : "10"))
        } else if let lt = libraryType, let t = PlexMapping.plexTypeNumber(for: lt) { q.append(("type", String(t))) }
        q.append(("sort", query.sort == .random ? "random" : "\(sortKey(query.sort)):\(query.ascending ? "asc" : "desc")"))
        if query.unwatchedOnly { q.append(("unwatched", "1")) }
        if query.inProgressOnly { q.append(("inProgress", "1")) }
        if let genreKey { q.append(("genre", genreKey)) }
        if let y = query.year { q.append(("year", String(y))) }
        if let d = query.decade { q.append(("decade", String(d - d % 10))) }
        if let r = query.resolution?.lowercased(), !r.isEmpty {
            q.append(("resolution", r == "2160" || r == "uhd" ? "4k" : r.replacingOccurrences(of: "p", with: "")))
        }
        if query.hdrOnly { q.append(("hdr", "1")) }
        if let s = query.search?.trimmingCharacters(in: .whitespaces), !s.isEmpty { q.append(("title", s)) }
        q.append(("X-Plex-Container-Start", String(query.offset)))
        q.append(("X-Plex-Container-Size", String(query.limit)))
        return q
    }

    public func items(in libraryID: String, query: MSQuery) async throws -> MSPage {
        var genreKey: String?
        if let g = query.genre, !g.isEmpty {
            let dirs = PlexMapping.container(try await json(.get, "/library/sections/\(libraryID)/genre"))["Directory"]?.arrayValue ?? []
            genreKey = dirs.first { $0["title"]?.stringValue?.caseInsensitiveCompare(g) == .orderedSame }?["key"]?.stringValue ?? g
        }
        let q = Self.itemsQuery(query, libraryType: await libraryType(libraryID), genreKey: genreKey)
        let j = try await json(.get, "/library/sections/\(libraryID)/all", query: q)
        rememberParts(j)
        let c = PlexMapping.container(j)
        let items = PlexMapping.items(j)
        return MSPage(items: items, total: c["totalSize"]?.intValue ?? (query.offset + items.count), offset: c["offset"]?.intValue ?? query.offset)
    }

    public func item(_ id: String) async throws -> MSItem {
        let items = try await metadata("/library/metadata/\(id)", query: [
            ("includeMarkers", "1"), ("includeChapters", "1"), ("includeGuids", "1"), ("includeExtras", "1"),
        ])
        guard let item = items.first else { throw APIError.http(status: 404, message: "Item \(id) not found") }
        return item
    }

    /// Plex keeps lyrics as a stream of type 4 on the track's part (LRC or TXT from the file or LyricFind).
    public func lyrics(for track: MSItem) async -> String? {
        guard let j = try? await json(.get, "/library/metadata/\(track.id)") else { return nil }
        let meta = PlexMapping.container(j)["Metadata"]?.arrayValue?.first
        let streams = (meta?["Media"]?.arrayValue ?? []).flatMap { $0["Part"]?.arrayValue ?? [] }.flatMap { $0["Stream"]?.arrayValue ?? [] }
        guard let s = streams.first(where: { $0["streamType"]?.intValue == 4 }),
              let key = s["key"]?.stringValue ?? s["id"]?.stringValue.map({ "/library/streams/\($0)" }),
              let (data, resp) = try? await http.send(.get, key), resp.statusCode == 200 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    public func children(of id: String) async throws -> [MSItem] {
        try await metadata("/library/metadata/\(id)/children", query: [("includeGuids", "1")])
    }

    public func search(_ text: String, limit: Int) async throws -> [MSItem] {
        let j = try await json(.get, "/hubs/search", query: [("query", text), ("limit", String(limit)), ("includeGuids", "1")])
        let order: [MSItem.Kind: Int] = [.movie: 0, .show: 1, .episode: 2, .artist: 3, .album: 4, .track: 5, .collection: 6, .playlist: 7]
        return PlexMapping.hubs(j).flatMap(\.items).filter { order[$0.kind] != nil }
            .enumerated().sorted { (order[$0.element.kind]!, $0.offset) < (order[$1.element.kind]!, $1.offset) }.map(\.element)
    }

    public func related(to id: String) async throws -> [MSItem] {
        let j = try await json(.get, "/library/metadata/\(id)/related", query: [("includeGuids", "1")])
        var seen = Set<String>()
        return (PlexMapping.hubs(j).flatMap(\.items) + PlexMapping.items(j)).filter { $0.id != id && seen.insert($0.id).inserted }
    }

    public func extras(of id: String) async throws -> [MSItem] {
        try await metadata("/library/metadata/\(id)/extras")
    }

    public func collections(in libraryID: String) async throws -> [MSItem] {
        try await metadata("/library/sections/\(libraryID)/collections")
    }

    public func playlists() async throws -> [MSItem] {
        try await metadata("/playlists")
    }

    public func genres(in libraryID: String) async throws -> [String] {
        let c = PlexMapping.container(try await json(.get, "/library/sections/\(libraryID)/genre"))
        return (c["Directory"]?.arrayValue ?? []).compactMap { $0["title"]?.stringValue }
    }

    /// Items featuring a person. `personID` is the tag id of `MSPerson.id` (Plex `Role.id`).
    public func personItems(_ personID: String) async throws -> [MSItem] {
        do {
            return try await metadata("/library/people/\(personID)/media", query: [("includeGuids", "1")])
        } catch APIError.http(status: 404, message: _) {
            // Older servers: filter every movie/show library by actor.
            var out: [MSItem] = []
            for lib in try await libraries() where lib.type == .movies || lib.type == .shows {
                out += try await metadata("/library/sections/\(lib.id)/all", query: [("actor", personID), ("includeGuids", "1")])
            }
            return out
        }
    }

    // MARK: Watch state

    public func setWatched(_ id: String, watched: Bool) async throws {
        try await http.send(.get, watched ? "/:/scrobble" : "/:/unscrobble",
                            query: [("key", id), ("identifier", Self.libraryIdentifier)])
    }

    /// `rating` on the 0–10 scale; nil clears it.
    public func setRating(_ id: String, rating: Double?) async throws {
        let value = rating.map { String(format: "%g", max(0, min(10, $0))) } ?? "-1"
        try await http.send(.put, "/:/rate", query: [("key", id), ("identifier", Self.libraryIdentifier), ("rating", value)])
    }

    /// Saves the audio/subtitle choice on the server. A nil subtitle means "none"; a nil audio leaves it unchanged.
    public func setStreams(partID: String, itemID: String, audioStreamID: String?, subtitleStreamID: String?) async throws {
        try await saveStreams(partID: partID, audioStreamID: audioStreamID, subtitleStreamID: subtitleStreamID ?? "0")
    }

    // MARK: Playback

    /// URL of the original file for a part.
    public func directURL(part: MSPart) -> URL? {
        let key = partKeys.withLock { $0[part.id] } ?? "/library/parts/\(part.id)/0/file.\(part.container ?? "mkv")"
        return tokenURL(key)
    }

    /// What Plex will do (direct stream vs transcode) for an HLS request with these options.
    public func decision(for item: MSItem, options: MSStreamOptions, capabilities: MSClientCapabilities,
                         sessionID: String = UUID().uuidString.lowercased()) async throws -> PlexDecision {
        guard let sel = PlexPlayback.select(item, options: options) else { throw PlexPlaybackError.noPlayableMedia }
        let q = PlexPlayback.transcodeQuery(item: item, mediaIndex: sel.mediaIndex, part: sel.part, options: options,
                                            capabilities: capabilities, sessionID: sessionID, client: client, token: token)
        return PlexDecision.parse(try await json(.get, "/video/:/transcode/universal/decision", query: q))
    }

    /// The decision recorded when the HLS session `sessionID` was planned (nil if not checked).
    public func lastDecision(sessionID: String) -> PlexDecision? { decisions.withLock { $0[sessionID] } }

    /// HLS master playlist URL for a remux/transcode session (no network call).
    public func hlsURL(for item: MSItem, options: MSStreamOptions, capabilities: MSClientCapabilities, sessionID: String) throws -> URL {
        guard let sel = PlexPlayback.select(item, options: options) else { throw PlexPlaybackError.noPlayableMedia }
        let q = PlexPlayback.transcodeQuery(item: item, mediaIndex: sel.mediaIndex, part: sel.part, options: options,
                                            capabilities: capabilities, sessionID: sessionID, client: client, token: token)
        return try http.url(path: "/video/:/transcode/universal/start.m3u8", query: q)
    }

    public func playbackURL(for item: MSItem, options: MSStreamOptions, capabilities: MSClientCapabilities) async throws -> MSPlaybackURL {
        var item = item
        if item.media.first?.parts.first?.streams.isEmpty ?? true { item = try await self.item(item.id) }
        guard let sel = PlexPlayback.select(item, options: options) else { throw PlexPlaybackError.noPlayableMedia }
        if PlexPlayback.canDirectPlay(media: sel.media, part: sel.part, options: options, capabilities: capabilities),
           let url = directURL(part: sel.part) {
            return .direct(url)
        }
        // The transcoder follows the part's saved stream selection, not the request's stream ids: save the chosen
        // audio (and the subtitle to burn) first. A subtitle that isn't burned stays as the user left it.
        let audio = PlexPlayback.audioStream(in: sel.part, options: options)
        let burned = options.burnSubtitles ? PlexPlayback.subtitleStream(in: sel.part, options: options) : nil
        let audioChange = audio.flatMap { a in a.isSelected ? nil : a.id }
        if audioChange != nil || burned.map({ !$0.isSelected }) == true {
            try await saveStreams(partID: sel.part.id, audioStreamID: audioChange, subtitleStreamID: burned?.id)
        }
        let session = UUID().uuidString.lowercased()
        // PMS refuses `start.m3u8` for a session without a decision ("session lacking decision"), so it is
        // always asked first, with the same session id.
        if preflightDecision {
            let d = try await decision(for: item, options: options, capabilities: capabilities, sessionID: session)
            decisions.withLock { $0[session] = d }
            if !d.isPlayable { throw PlexPlaybackError.unplayable(d.generalText ?? d.transcodeText ?? "Plex can't stream this item.") }
            if d.videoDecision == "transcode" && !options.allowVideoTranscode && !options.burnSubtitles {
                throw PlexPlaybackError.videoTranscodeRequired(d)
            }
        }
        return .hls(try hlsURL(for: item, options: options, capabilities: capabilities, sessionID: session), sessionID: session, timeline: .wholeFile)
    }

    /// `PUT /library/parts/{id}` with only the given choices (nil leaves that kind unchanged, "0" = no subtitle).
    func saveStreams(partID: String, audioStreamID: String?, subtitleStreamID: String?) async throws {
        var q: [(String, String)] = []
        if let a = audioStreamID { q.append(("audioStreamID", a)) }
        if let s = subtitleStreamID { q.append(("subtitleStreamID", s)) }
        guard !q.isEmpty else { return }
        q.append(("allParts", "1"))
        try await http.send(.put, "/library/parts/\(partID)", query: q)
    }

    /// Sidecar subtitle files (`/library/streams/{id}`). Embedded subtitles have no download endpoint on PMS
    /// (1.43 answers 501 for them), so nil is returned and the player must use the stream itself.
    public func subtitleURL(_ stream: MSStream, item: MSItem) -> URL? {
        guard stream.type == .subtitle, stream.isExternal else { return nil }
        return tokenURL(stream.externalURLPath ?? "/library/streams/\(stream.id)")
    }

    /// Plex BIF thumbnail index (needs "Generate video preview thumbnails" on the server).
    public func trickplayURL(for item: MSItem) -> URL? {
        guard let part = item.media.first?.parts.first else { return nil }
        return tokenURL("/library/parts/\(part.id)/indexes/sd")
    }

    public func reportProgress(item: MSItem, state: MSPlaybackState, position: TimeInterval, sessionID: String) async throws {
        var q: [(String, String)] = [
            ("ratingKey", item.id), ("key", "/library/metadata/\(item.id)"), ("state", state.rawValue),
            ("time", String(Int((position * 1000).rounded()))),
        ]
        if let d = item.duration ?? item.media.first?.duration { q.append(("duration", String(Int((d * 1000).rounded())))) }
        q.append(("hasMDE", "1"))
        try await http.send(.get, "/:/timeline", query: q, headers: ["X-Plex-Session-Identifier": sessionID])
        if state == .stopped { decisions.withLock { _ = $0.removeValue(forKey: sessionID) } }
    }

    public func stopTranscode(sessionID: String) async {
        _ = try? await http.send(.get, "/video/:/transcode/universal/stop", query: [("session", sessionID)])
        decisions.withLock { _ = $0.removeValue(forKey: sessionID) }
    }

    // MARK: Images

    public func imageURL(_ path: String?, width: Int, height: Int?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return tokenURL("/photo/:/transcode", query: [
            ("width", String(width)), ("height", String(height ?? width)), ("minSize", "1"), ("upscale", "1"), ("url", path),
        ])
    }

    // MARK: Administration

    public func sessions() async throws -> [MSSession] {
        PlexMapping.sessions(try await json(.get, "/status/sessions"))
    }

    /// `GET /status/sessions/terminate` (needs Plex Pass on the server). `session.id` is the `Session.id`.
    public func stopSession(_ session: MSSession, reason: String) async throws {
        var q: [(String, String)] = [("sessionId", session.id)]
        let r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        q.append(("reason", r.isEmpty ? "Playback was stopped by the server owner." : r))
        try await http.send(.get, "/status/sessions/terminate", query: q)
    }

    /// The signed-in account's plays (`/status/sessions/history/all`), enriched with each title's metadata
    /// (length, genres, external ids) so callers can compute stats and open the title.
    public func history(limit: Int) async throws -> [MSHistoryEntry] {
        var q: [(String, String)] = [("sort", "viewedAt:desc"), ("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", String(limit))]
        if let account = await historyAccountID() { q.append(("accountID", account)) }
        var entries = PlexMapping.history(try await json(.get, "/status/sessions/history/all", query: q))

        // Batch-load the titles (and the shows of episodes, for genres) that still exist.
        let ids = Array(Set(entries.map(\.item.id) + entries.compactMap(\.item.grandparentID)).filter { !$0.hasPrefix("history-") })
        var full: [String: MSItem] = [:]
        let chunks = stride(from: 0, to: ids.count, by: 40).map { Array(ids[$0..<min($0 + 40, ids.count)]) }
        await withTaskGroup(of: [MSItem].self) { group in
            for chunk in chunks {
                group.addTask { [self] in (try? await metadata("/library/metadata/\(chunk.joined(separator: ","))")) ?? [] }
            }
            for await items in group { for i in items { full[i.id] = i } }
        }
        for i in entries.indices {
            guard var item = full[entries[i].item.id] else { continue }
            if item.genres.isEmpty, let show = item.grandparentID.flatMap({ full[$0] }) { item.genres = show.genres }
            entries[i].item = item
        }
        return entries
    }

    /// History is per server: the owner's local account is 1, others use their plex.tv id. Nil (no filter) when unknown.
    private func historyAccountID() async -> String? {
        if let cached = historyAccount.withLock({ $0 }) { return cached }
        var id: String?
        if !token.isEmpty, let account = try? await PlexAuth(client: client).account(token: token), account.id > 0 {
            let owner = (try? await json(.get, "/")).flatMap { PlexMapping.container($0)["myPlexUsername"]?.stringValue }
            id = owner.map { $0 == account.username || $0 == account.email } == true ? "1" : String(account.id)
        }
        historyAccount.withLock { $0 = .some(id) }
        return id
    }

    public func refreshMetadata(_ id: String) async throws {
        try await http.send(.put, "/library/metadata/\(id)/refresh")
    }

    public func scanLibrary(_ libraryID: String) async throws {
        try await http.send(.get, "/library/sections/\(libraryID)/refresh")
    }

    // MARK: Real time

    /// WebSocket notifications (`/:/websockets/notifications`), reconnecting with backoff until cancelled.
    public func events() -> AsyncStream<MSEvent> {
        PlexEventStream.make(provider: self)
    }

    func notificationsURL() -> URL? {
        guard let base = http.baseURL, var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = comps.scheme == "https" ? "wss" : "ws"
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        comps.path = path + "/:/websockets/notifications"
        var items: [URLQueryItem] = []
        if !token.isEmpty { items.append(URLQueryItem(name: "X-Plex-Token", value: token)) }
        comps.queryItems = items.isEmpty ? nil : items
        return comps.url
    }

    var webSocketSession: URLSession { http.session }
}
