import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import PilothouseKit

// MARK: - Fixtures

/// JSON captured from PMS 1.43 (`Scripts/ci/plex-test-server.sh`) plus hand-written samples for what an
/// unclaimed, offline server can't produce (markers, cast, Dolby Vision, plex.tv answers).
enum PlexFixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Resources/plex"),
                               "missing fixture \(name).json")
        return try Data(contentsOf: url)
    }
    static func json(_ name: String) throws -> JSONValue {
        try JSONCoding.decoder.decode(JSONValue.self, from: data(name))
    }
    static func item(_ name: String) throws -> MSItem {
        try #require(PlexMapping.items(json(name)).first)
    }
    static let client = PlexClientIdentity(identifier: "test-client", version: "2.0", platformVersion: "26.0", deviceName: "Test Mac")
}

// MARK: - Mapping

@Suite("Plex mapping")
struct PlexMappingTests {
    @Test func libraries() throws {
        let libs = PlexMapping.libraries(try PlexFixture.json("sections"))
        #expect(libs.map(\.title) == ["Movies", "TV Shows", "Music"])
        #expect(libs.map(\.type) == [.movies, .shows, .music])
        #expect(libs.allSatisfy { !$0.id.isEmpty })
    }

    @Test func hdrRemuxSample() throws {
        let item = try PlexFixture.item("movie-hdr")
        #expect(item.kind == .movie)
        #expect(item.year == 2002)
        #expect(item.duration == 20.02)
        #expect(item.libraryID == "1")
        #expect(item.summary == nil) // empty strings are dropped
        let media = try #require(item.media.first)
        #expect(media.container == "mkv")
        #expect(media.resolutionLabel == "1080p")
        #expect(media.dynamicRange == .hdr10)
        let part = try #require(media.parts.first)
        #expect(part.file?.hasSuffix(".mkv") == true)
        let video = try #require(part.video)
        #expect(video.codec == "hevc")
        #expect(video.bitDepth == 10)
        #expect(video.profile == "main 10")
        #expect(video.frameRate == 23.976)
        #expect(video.dynamicRange == .hdr10)
        #expect(part.audio.map(\.codec) == ["eac3", "ac3"])
        let eac3 = part.audio[0]
        #expect(eac3.channels == 6)
        #expect(eac3.isDefault && eac3.isSelected)
        #expect(eac3.title == "English 5.1")
        #expect(eac3.languageCode == "eng")
        #expect(eac3.displayTitle == "English (EAC3 5.1)")
        #expect(part.audio[1].language == "Français")
        let sub = try #require(part.subtitles.first)
        #expect(sub.codec == "srt")
        #expect(!sub.isExternal)
        #expect(sub.externalURLPath == nil)
        #expect(sub.languageCode == "fra")
        #expect(item.chapters.map(\.title) == ["Opening", "Middle", "Ending"])
        #expect(item.chapters[1].start == 6.666)
        #expect(item.chapters.allSatisfy { $0.type == .chapter })
    }

    @Test func losslessSample() throws {
        let item = try PlexFixture.item("movie-lossless")
        let media = try #require(item.media.first)
        #expect(media.resolutionLabel == "4K")
        #expect(media.audioCodec == "truehd")
        let part = try #require(media.parts.first)
        #expect(part.video?.width == 3840)
        #expect(part.video?.dynamicRange == .sdr)
        #expect(part.audio.map(\.codec) == ["truehd", "dts"]) // "dca" normalized
        #expect(part.audio[1].profile == "dts")
        #expect(part.audio[1].languageCode == "jpn")
        #expect(part.subtitles.map(\.codec) == ["ass"])
        #expect(!part.subtitles[0].isImageSubtitle)
    }

    @Test func sidecarSubtitle() throws {
        let item = try PlexFixture.item("movie-direct")
        let part = try #require(item.media.first?.parts.first)
        #expect(part.container == "mp4")
        let sidecar = try #require(part.subtitles.first)
        #expect(sidecar.isExternal)
        #expect(sidecar.externalURLPath?.hasPrefix("/library/streams/") == true)
        #expect(sidecar.codec == "srt")
        #expect(item.chapters.count == 3)
    }

    @Test func richMetadata() throws {
        let item = try PlexFixture.item("movie-rich")
        #expect(item.ids == ExternalIDs(tmdb: 27205, tvdb: 1234, imdb: "tt1375666"))
        #expect(item.genres == ["Science Fiction", "Action"])
        #expect(item.directors == ["Christopher Nolan"])
        #expect(item.studio == "Warner Bros. Pictures")
        #expect(item.cast.map(\.name) == ["Leonardo DiCaprio", "Elliot Page"])
        #expect(item.cast[0].role == "Cobb")
        #expect(item.cast[0].id == "20")
        #expect(item.cast[0].thumb != nil)
        #expect(item.logo == "/library/metadata/4242/clearLogo/1700000001")
        #expect(item.resumePosition == 1234.567)
        #expect(item.duration == 8880)
        #expect(item.progress != nil)
        #expect(item.viewCount == 2)
        #expect(item.isWatched)
        #expect(item.lastViewedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(item.addedAt == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(item.releaseDate != nil)
        #expect(item.userRating == 8)
        #expect(item.criticRating == 8.7)
        #expect(item.audienceRating == 9.1)
        #expect(item.tagline == "Your mind is the scene of the crime.")
        #expect(item.contentRating == "PG-13")
        #expect(item.markers == [MSMarker(type: .intro, start: 30, end: 95.5), MSMarker(type: .credits, start: 8500, end: 8880)])
        #expect(item.chapters.count == 2)

        let media = try #require(item.media.first)
        #expect(media.name == "4K Remux")
        #expect(media.bitrate == 62000)
        #expect(media.dynamicRange == .dolbyVision)
        #expect(media.hasAtmos)
        let part = try #require(media.parts.first)
        #expect(part.size == 68_719_476_736)
        #expect(part.video?.doviProfile == 8)
        let truehd = part.audio[0]
        #expect(truehd.isAtmos && truehd.channels == 8)
        #expect(part.audio[1].codec == "dts")
        #expect(part.audio[1].profile == "dts-hd ma")
        #expect(!part.audio[1].isAtmos)
        #expect(part.audio[2].title == "Commentary")
        let pgs = part.subtitles[0]
        #expect(pgs.isImageSubtitle && pgs.isForced && !pgs.isExternal)
        let sdh = part.subtitles[1]
        #expect(sdh.isHearingImpaired && sdh.isSelected && sdh.isExternal)
        #expect(sdh.externalURLPath == "/library/streams/706")
        #expect(part.subtitles[2].codec == "ass")
    }

    @Test func dynamicRangeVariants() throws {
        func range(_ fields: String) throws -> MSDynamicRange? {
            let j = try JSONCoding.decoder.decode(JSONValue.self, from: Data("{\"id\":1,\"streamType\":1,\"codec\":\"hevc\"\(fields)}".utf8))
            return PlexMapping.stream(j)?.dynamicRange
        }
        #expect(try range("") == .sdr)
        #expect(try range(",\"colorTrc\":\"smpte2084\"") == .hdr10)
        #expect(try range(",\"colorTrc\":\"arib-std-b67\"") == .hlg)
        #expect(try range(",\"colorTrc\":\"smpte2084\",\"DOVIPresent\":true,\"DOVIProfile\":5") == .dolbyVision)
        #expect(try range(",\"colorTrc\":\"smpte2084\",\"displayTitle\":\"4K HDR10+\"") == .hdr10Plus)
        // Lyrics streams are ignored.
        let lyrics = try JSONCoding.decoder.decode(JSONValue.self, from: Data("{\"id\":9,\"streamType\":4,\"codec\":\"lrc\"}".utf8))
        #expect(PlexMapping.stream(lyrics) == nil)
    }

    @Test func episodeAndChildren() throws {
        let ep = try PlexFixture.item("episode")
        #expect(ep.kind == .episode)
        #expect(ep.episodeCode == "S01E01")
        #expect(ep.parentID != nil && ep.grandparentID != nil)
        #expect(ep.grandparentTitle?.isEmpty == false)
        #expect(ep.grandparentThumb != nil)
        let part = try #require(ep.media.first?.parts.first)
        #expect(part.audio.first?.codec == "flac")
        #expect(part.subtitles.first?.isForced == true)

        let seasons = PlexMapping.items(try PlexFixture.json("show-children"))
        #expect(seasons.count == 2)
        #expect(seasons.allSatisfy { $0.kind == .season })
        #expect(seasons.map(\.index) == [1, 2])
        #expect(seasons.first?.leafCount == 3)
        let episodes = PlexMapping.items(try PlexFixture.json("season-children"))
        #expect(episodes.count == 3)
        #expect(episodes.map(\.index) == [1, 2, 3])
        #expect(episodes.allSatisfy { $0.kind == .episode && $0.parentIndex == 1 })
    }

    @Test func hubsAndSearch() throws {
        let hubs = PlexMapping.hubs(try PlexFixture.json("hubs"))
        #expect(hubs.first { $0.id == "home.continue" }?.style == .continueWatching)
        #expect(hubs.first { $0.id == "home.ondeck" }?.style == .upNext)
        let recent = try #require(hubs.first { $0.id == "home.movies.recent" })
        #expect(recent.style == .recentlyAdded)
        #expect(!recent.items.isEmpty)
        #expect(hubs.first { $0.id == "home.playlists" }?.style == .other)
        #expect(PlexMapping.hubStyle("movie.recentlyadded.1") == .recentlyAdded)
        #expect(PlexMapping.hubStyle("music.recent.added.3") == .recentlyAdded)
        #expect(PlexMapping.hubStyle("tv.recentlyaired.2") == .other)
        #expect(PlexMapping.hubStyle("movie.inprogress.1") == .continueWatching)

        let found = PlexMapping.hubs(try PlexFixture.json("search")).flatMap(\.items)
        #expect(found.contains { $0.kind == .movie })
        #expect(found.contains { $0.kind == .artist })
        #expect(found.contains { $0.kind == .album })
    }

    @Test func pagedItems() throws {
        let j = try PlexFixture.json("items-page")
        let c = PlexMapping.container(j)
        #expect(c["totalSize"]?.intValue ?? 0 >= 4)
        #expect(c["offset"]?.intValue == 1)
        #expect(PlexMapping.items(j).count == 2)
    }

    @Test func sessions() throws {
        let s = try #require(PlexMapping.sessions(try PlexFixture.json("sessions")).first)
        #expect(s.id == "s-abc")
        #expect(s.user == "Admin")
        #expect(s.player == "Studio")
        #expect(s.state == "paused")
        #expect(s.position == 12)
        #expect(s.decision == "transcode")
        #expect(s.bandwidthKbps == 2500)
        #expect(s.item.episodeCode == "S01E01")
        #expect(s.videoDecision == "copy" && s.audioDecision == "transcode")
        #expect(s.transcodeReasons == ["Audio"], "no codecs in this sample: the reason is just the track")
        #expect(s.isLocal == true && s.device == "Pilothouse · macOS")
        #expect(s.progress == 0.6)
    }

    @Test func sessionsDirectPlayAndRemux() throws {
        let all = PlexMapping.sessions(try PlexFixture.json("sessions-direct"))
        #expect(all.count == 2)
        let d = all[0]
        #expect(d.id == "direct-1" && d.decision == "directplay" && d.containerDecision == "directplay")
        #expect(d.userThumb == "https://plex.tv/users/abc/avatar" && d.player == "Living Room")
        #expect(d.device == "Plex for Apple TV · tvOS" && d.bandwidthKbps == 41000 && d.progress == 0.25)
        #expect(d.transcodeReasons.isEmpty && !d.isPaused)
        let r = all[1]
        #expect(r.decision == "copy" && r.containerDecision == "transcode" && r.isLocal == false)
        #expect(r.transcodeReasons == ["Container: MKV → MPEGTS"])
        #expect(r.state == "buffering")
    }

    @Test func history() throws {
        let h = PlexMapping.history(try PlexFixture.json("history"))
        #expect(h.map(\.id) == ["1203", "1202", "1100"])
        #expect(h[0].item.kind == .episode && h[0].item.grandparentTitle == "Sample Show" && h[0].item.grandparentID == "6")
        #expect(h[0].viewedAt == Date(timeIntervalSince1970: 1764200000))
        #expect(h[1].item.id == "3" && h[1].item.kind == .movie)
        #expect(h[2].item.id == "history-1100" && h[2].item.title == "Deleted Movie", "deleted titles keep a synthetic id")
        #expect(h[0].device == "5")
    }

    @Test func notifications() throws {
        let messages = try #require(PlexFixture.json("notifications").arrayValue)
        let events = messages.map(PlexMapping.events)
        #expect(events[0] == [.itemAdded(id: "77"), .itemRemoved(id: "78")])
        #expect(events[1] == [.itemUpdated(id: "79")])
        #expect(events[2] == [.libraryUpdated(libraryID: "1")])
        #expect(events[3].isEmpty) // progress updates are ignored
        #expect(events[4] == [.playbackProgress(itemID: "42", position: 61), .sessionsChanged])
        #expect(events[5] == [.sessionsChanged])
        #expect(events[6].isEmpty)
    }

    @Test func decision() throws {
        let d = PlexDecision.parse(try PlexFixture.json("decision-remux"))
        #expect(d.isPlayable)
        #expect(d.generalCode == 1001)
        #expect(d.kind == .directStream)
        #expect(d.videoDecision == "copy")
        #expect(d.audioDecision == "transcode")
        #expect(d.audioCodec == "eac3")
        #expect(d.convertsAudio)
        #expect(d.protocol == "hls")
        #expect(d.label == "Remux")
    }
}

// MARK: - Playback planning and URLs

@Suite("Plex playback")
struct PlexPlaybackTests {
    let caps = MSClientCapabilities()

    func provider(token: String = "tok en/1") -> PlexProvider {
        PlexProvider(config: ServiceConfig(kind: .plex, url: "http://plex.test:32400/", token: token), client: PlexFixture.client)
    }

    func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    }

    @Test func directPlayDecision() throws {
        let direct = try PlexFixture.item("movie-direct")
        let m = direct.media[0]
        var opts = MSStreamOptions()
        #expect(PlexPlayback.canDirectPlay(media: m, part: m.parts[0], options: opts, capabilities: caps))
        // A sidecar text subtitle is rendered by the player: still direct.
        opts.subtitleStreamID = m.parts[0].subtitles[0].id
        #expect(PlexPlayback.canDirectPlay(media: m, part: m.parts[0], options: opts, capabilities: caps))
        opts.burnSubtitles = true
        #expect(!PlexPlayback.canDirectPlay(media: m, part: m.parts[0], options: opts, capabilities: caps))
        opts = MSStreamOptions(); opts.maxBitrateKbps = 500
        #expect(!PlexPlayback.canDirectPlay(media: m, part: m.parts[0], options: opts, capabilities: caps))

        let hdr = try PlexFixture.item("movie-hdr").media[0]
        #expect(!PlexPlayback.canDirectPlay(media: hdr, part: hdr.parts[0], options: MSStreamOptions(), capabilities: caps))

        // Image subtitles always need the server (or the lossless engine).
        let rich = try PlexFixture.item("movie-rich").media[0]
        var part = rich.parts[0]
        part.container = "mp4"
        opts = MSStreamOptions(); opts.audioStreamID = "704"; opts.subtitleStreamID = "705"
        #expect(!PlexPlayback.canDirectPlay(media: rich, part: part, options: opts, capabilities: caps))
        opts.subtitleStreamID = "706"
        #expect(PlexPlayback.canDirectPlay(media: rich, part: part, options: opts, capabilities: caps))
        opts.audioStreamID = "702" // TrueHD
        #expect(!PlexPlayback.canDirectPlay(media: rich, part: part, options: opts, capabilities: caps))
    }

    @Test func streamSelection() throws {
        let part = try PlexFixture.item("movie-rich").media[0].parts[0]
        var opts = MSStreamOptions()
        #expect(PlexPlayback.audioStream(in: part, options: opts)?.id == "702") // server-selected
        opts.audioStreamID = "703"
        #expect(PlexPlayback.audioStream(in: part, options: opts)?.id == "703")
        #expect(PlexPlayback.subtitleStream(in: part, options: opts) == nil)
        opts.subtitleStreamID = "0"
        #expect(PlexPlayback.subtitleStream(in: part, options: opts) == nil)
        opts.subtitleStreamID = "705"
        #expect(PlexPlayback.subtitleStream(in: part, options: opts)?.codec == "pgs")
    }

    @Test func audioTargets() {
        // AAC in the list makes PMS convert to AAC, so it is only declared when it can be copied.
        #expect(PlexPlayback.hlsAudioTargets(sourceAudio: "truehd", capabilities: caps) == ["eac3"])
        #expect(PlexPlayback.hlsAudioTargets(sourceAudio: "eac3", capabilities: caps) == ["eac3"])
        #expect(PlexPlayback.hlsAudioTargets(sourceAudio: "aac", capabilities: caps) == ["eac3", "aac"])
        #expect(PlexPlayback.hlsAudioTargets(sourceAudio: "flac", capabilities: caps) == ["eac3"])
    }

    @Test func transcodeQuery() throws {
        let item = try PlexFixture.item("movie-rich")
        var opts = MSStreamOptions()
        opts.audioStreamID = "702"
        opts.startAt = 61.8
        let q = Dictionary(PlexPlayback.transcodeQuery(item: item, mediaIndex: 0, part: item.media[0].parts[0], options: opts, capabilities: caps,
                                                      sessionID: "sess", client: PlexFixture.client, token: "t").map { ($0.0, $0.1) },
                           uniquingKeysWith: { $1 })
        #expect(q["path"] == "/library/metadata/4242")
        #expect(q["protocol"] == "hls")
        #expect(q["directPlay"] == "0")
        #expect(q["directStream"] == "1")
        #expect(q["directStreamAudio"] == "0") // TrueHD can't be copied
        #expect(q["subtitles"] == "none")
        #expect(q["subtitleStreamID"] == "0")
        #expect(q["audioStreamID"] == "702")
        #expect(q["offset"] == "61")
        #expect(q["session"] == "sess")
        #expect(q["X-Plex-Session-Identifier"] == "sess")
        #expect(q["X-Plex-Client-Identifier"] == "test-client")
        #expect(q["X-Plex-Product"] == "Pilothouse")
        #expect(q["X-Plex-Platform"] == "macOS")
        #expect(q["X-Plex-Token"] == "t")
        let extra = try #require(q["X-Plex-Client-Profile-Extra"])
        #expect(extra.contains("add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4&videoCodec=hevc,h264&audioCodec=eac3)"))
        #expect(PlexPlayback.hlsContainer(sourceVideoCodec: "hevc", capabilities: caps) == "mp4")
        #expect(PlexPlayback.hlsContainer(sourceVideoCodec: "h264", capabilities: caps) == "mpegts")
        #expect(extra.contains("name=video.width&value=3840"))
        #expect(extra.contains("name=video.height&value=2160"))

        opts.subtitleStreamID = "705"
        opts.burnSubtitles = true
        let burn = Dictionary(PlexPlayback.transcodeQuery(item: item, mediaIndex: 0, part: item.media[0].parts[0], options: opts, capabilities: caps,
                                                         sessionID: "s2", client: PlexFixture.client, token: "").map { ($0.0, $0.1) },
                              uniquingKeysWith: { $1 })
        #expect(burn["subtitles"] == "burn")
        #expect(burn["subtitleStreamID"] == "705")
        #expect(burn["X-Plex-Token"] == nil)
    }

    @Test func urls() throws {
        let p = provider()
        let image = try #require(p.imageURL("/library/metadata/1/thumb/2?x=1", width: 300, height: 450))
        #expect(image.path == "/photo/:/transcode")
        let iq = query(image)
        #expect(iq["url"] == "/library/metadata/1/thumb/2?x=1")
        #expect(iq["width"] == "300" && iq["height"] == "450" && iq["minSize"] == "1" && iq["upscale"] == "1")
        #expect(iq["X-Plex-Token"] == "tok en/1")
        #expect(image.absoluteString.contains("url=%2Flibrary%2Fmetadata%2F1%2Fthumb%2F2%3Fx%3D1"))
        #expect(p.imageURL(nil, width: 10, height: nil) == nil)

        let rich = try PlexFixture.item("movie-rich")
        let trick = try #require(p.trickplayURL(for: rich))
        #expect(trick.path == "/library/parts/601/indexes/sd")
        let sdh = rich.media[0].parts[0].subtitles[1]
        #expect(p.subtitleURL(sdh, item: rich)?.path == "/library/streams/706")
        #expect(p.subtitleURL(rich.media[0].parts[0].subtitles[2], item: rich) == nil) // embedded

        // Direct play uses the part key Plex returned (timestamped path).
        p.rememberParts(try PlexFixture.json("movie-rich"))
        let direct = try #require(p.directURL(part: rich.media[0].parts[0]))
        #expect(direct.path == "/library/parts/601/1600000000/file.mkv")
        #expect(query(direct)["X-Plex-Token"] == "tok en/1")

        let ws = try #require(p.notificationsURL())
        #expect(ws.scheme == "ws")
        #expect(ws.path == "/:/websockets/notifications")
        let https = PlexProvider(config: ServiceConfig(kind: .plex, url: "https://h.example/plex", token: ""), client: PlexFixture.client)
        #expect(https.notificationsURL()?.absoluteString == "wss://h.example/plex/:/websockets/notifications")
    }

    @Test func musicLevelQuery() {
        var q = MSQuery()
        func type(_ lt: MSLibraryType) -> String? {
            Dictionary(PlexProvider.itemsQuery(q, libraryType: lt, genreKey: nil), uniquingKeysWith: { $1 })["type"]
        }
        #expect(type(.music) == "8")
        q.musicLevel = .albums; #expect(type(.music) == "9")
        q.musicLevel = .tracks; #expect(type(.music) == "10")
        q.musicLevel = .artists; #expect(type(.music) == "8")
        #expect(type(.movies) == "1")   // ignored outside music libraries
    }

    @Test func libraryQuery() {
        var q = MSQuery()
        var items = Dictionary(PlexProvider.itemsQuery(q, libraryType: .movies, genreKey: nil).map { ($0.0, $0.1) }, uniquingKeysWith: { $1 })
        #expect(items["type"] == "1")
        #expect(items["sort"] == "titleSort:asc")
        #expect(items["includeGuids"] == "1")
        #expect(items["X-Plex-Container-Start"] == "0")
        #expect(items["X-Plex-Container-Size"] == "120")
        q.sort = .added; q.ascending = false; q.unwatchedOnly = true; q.decade = 1994; q.year = 1995
        q.resolution = "4k"; q.hdrOnly = true; q.offset = 40; q.limit = 20
        items = Dictionary(PlexProvider.itemsQuery(q, libraryType: .shows, genreKey: "12").map { ($0.0, $0.1) }, uniquingKeysWith: { $1 })
        #expect(items["type"] == "2")
        #expect(items["sort"] == "addedAt:desc")
        #expect(items["unwatched"] == "1")
        #expect(items["genre"] == "12")
        #expect(items["year"] == "1995")
        #expect(items["decade"] == "1990")
        #expect(items["resolution"] == "4k")
        #expect(items["hdr"] == "1")
        #expect(items["X-Plex-Container-Start"] == "40")
        #expect(items["X-Plex-Container-Size"] == "20")
        q.sort = .random
        items = Dictionary(PlexProvider.itemsQuery(q, libraryType: nil, genreKey: nil).map { ($0.0, $0.1) }, uniquingKeysWith: { $1 })
        #expect(items["sort"] == "random")
        #expect(items["type"] == nil)
        for s in MSQuery.Sort.allCases where s != .random {
            #expect(["titleSort", "addedAt", "originallyAvailableAt", "rating", "lastViewedAt", "duration"].contains(PlexProvider.sortKey(s)))
        }
    }

    @Test func reconnectBackoff() {
        #expect((1...8).map { PlexEventStream.backoff(attempt: $0) } == [1, 2, 4, 8, 16, 30, 30, 30].map { Duration.seconds($0) })
    }
}

// MARK: - plex.tv

/// Serves canned plex.tv answers per host, so the auth tests run in parallel without a network.
final class PlexTVStub: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, Data)
    static let handlers = Mutex<[String: Handler]>([:])
    static let requests = Mutex<[String: [URLRequest]]>([:])

    static func session(host: String, _ handler: @escaping Handler) -> URLSession {
        handlers.withLock { $0[host] = handler }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [PlexTVStub.self]
        return URLSession(configuration: cfg)
    }
    static func seen(_ host: String) -> [URLRequest] { requests.withLock { $0[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let host = request.url?.host ?? ""
        Self.requests.withLock { $0[host, default: []].append(request) }
        guard let handler = Self.handlers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
        }
        let (status, body) = handler(request)
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("Plex auth")
struct PlexAuthTests {
    func auth(host: String, _ handler: @escaping PlexTVStub.Handler) -> PlexAuth {
        PlexAuth(client: PlexFixture.client, plexTV: URL(string: "https://\(host)")!, appURL: URL(string: "https://app.\(host)")!,
                 session: PlexTVStub.session(host: host, handler))
    }

    @Test func pinFlow() async throws {
        let polls = Mutex(0)
        let a = auth(host: "pin.test") { req in
            if req.httpMethod == "POST" { return (201, Data(#"{"id":4321,"code":"ABCD1234","clientIdentifier":"test-client","authToken":null}"#.utf8)) }
            let n = polls.withLock { $0 += 1; return $0 }
            let token = n >= 3 ? "\"account-token\"" : "null"
            return (200, Data(#"{"id":4321,"code":"ABCD1234","authToken":\#(token)}"#.utf8))
        }
        let pin = try await a.createPin()
        #expect(pin.id == 4321 && pin.code == "ABCD1234" && pin.authToken == nil)
        let create = try #require(PlexTVStub.seen("pin.test").first)
        #expect(create.url?.path == "/api/v2/pins")
        #expect(create.url?.query == "strong=true")
        #expect(create.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "test-client")
        #expect(create.value(forHTTPHeaderField: "X-Plex-Product") == "Pilothouse")
        #expect(create.value(forHTTPHeaderField: "X-Plex-Platform") == "macOS")
        #expect(create.value(forHTTPHeaderField: "X-Plex-Device-Name") == "Test Mac")
        #expect(create.value(forHTTPHeaderField: "X-Plex-Version") == "2.0")

        #expect(a.authURL(for: pin).absoluteString
                == "https://app.pin.test/auth#?clientID=test-client&code=ABCD1234&context%5Bdevice%5D%5Bproduct%5D=Pilothouse")

        let token = try await a.waitForToken(pin: pin, interval: .milliseconds(10), timeout: .seconds(5))
        #expect(token == "account-token")
        #expect(PlexTVStub.seen("pin.test").last?.url?.path == "/api/v2/pins/4321")
    }

    @Test func pinTimeoutAndCancellation() async throws {
        let a = auth(host: "slow.test") { _ in (200, Data(#"{"id":1,"code":"X","authToken":null}"#.utf8)) }
        let pin = PlexPin(id: 1, code: "X")
        await #expect(throws: APIError.self) { try await a.waitForToken(pin: pin, interval: .milliseconds(10), timeout: .milliseconds(50)) }
        let task = Task { try await a.waitForToken(pin: pin, interval: .milliseconds(20), timeout: .seconds(30)) }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // An expired (deleted) PIN answers 404.
        let gone = auth(host: "gone.test") { _ in (404, Data()) }
        await #expect(throws: APIError.loginFailed("The Plex code expired. Start again.")) {
            try await gone.waitForToken(pin: pin, interval: .milliseconds(10), timeout: .seconds(1))
        }
    }

    @Test func servers() async throws {
        let body = try PlexFixture.data("plextv-resources")
        let a = auth(host: "res.test") { _ in (200, body) }
        let servers = try await a.servers(token: "account-token")
        let req = try #require(PlexTVStub.seen("res.test").first)
        #expect(req.url?.path == "/api/v2/resources")
        let q = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(q.contains(URLQueryItem(name: "includeHttps", value: "1")))
        #expect(q.contains(URLQueryItem(name: "includeRelay", value: "0")))
        #expect(req.value(forHTTPHeaderField: "X-Plex-Token") == "account-token")

        #expect(servers.map(\.name) == ["Living Room PMS", "Friend's server"]) // the player is not a server
        let home = servers[0]
        #expect(home.owned && home.presence)
        #expect(home.accessToken == "server-token-owned")
        #expect(home.productVersion == "1.43.5.11079-b3b13e506")
        let order = home.preferredConnections
        #expect(order.first?.isLocal == true && order.first?.scheme == "https")
        #expect(order.last?.isRelay == true)
        let urls = try #require(home.suggestedURLs)
        #expect(urls.primary == "https://192-0-2-10.0123456789abcdef.plex.direct:32400")
        #expect(urls.fallback == "https://203-0-113-7.0123456789abcdef.plex.direct:32400")
        #expect(servers[1].suggestedURLs?.fallback == "")
        #expect(servers[1].accessToken == "server-token-shared")
    }

    @Test func homeUsers() async throws {
        let body = try PlexFixture.data("plextv-home-users")
        let a = auth(host: "home.test") { req in
            if req.httpMethod == "POST" {
                let pin = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pin" }?.value
                return pin == "1234" ? (201, Data(#"{"id":2,"uuid":"bbbb2222","authToken":"kids-token"}"#.utf8)) : (401, Data())
            }
            return (200, body)
        }
        let users = try await a.homeUsers(token: "t")
        #expect(users.map(\.title) == ["Admin", "Kids"])
        #expect(users[0].isAdmin && !users[0].isProtected)
        #expect(users[1].isProtected && users[1].isRestricted)
        #expect(users[1].username == nil)
        #expect(users.map(\.msUser) == [MSUser(id: "aaaa1111", name: "Admin", thumb: "https://plex.tv/users/aaaa1111/avatar", isAdmin: true),
                                        MSUser(id: "bbbb2222", name: "Kids", requiresPIN: true)])
        let token = try await a.switchUser(uuid: "bbbb2222", pin: "1234", token: "t")
        #expect(token == "kids-token")
        #expect(PlexTVStub.seen("home.test").last?.url?.path == "/api/v2/home/users/bbbb2222/switch")
        await #expect(throws: APIError.loginFailed("Wrong PIN.")) { try await a.switchUser(uuid: "bbbb2222", pin: "0000", token: "t") }
    }
}

// MARK: - Live (Scripts/ci/plex-test-server.sh)

/// Runs against the throwaway PMS of `Scripts/ci/plex-test-server.sh up` when `PILOTHOUSE_PLEX_URL` is set
/// (optionally `PILOTHOUSE_PLEX_TOKEN` for a claimed server). Every write is restored.
enum PlexLive {
    static let url = ProcessInfo.processInfo.environment["PILOTHOUSE_PLEX_URL"] ?? ""
    static var enabled: Bool { !url.isEmpty }
    static var config: ServiceConfig {
        ServiceConfig(kind: .plex, name: "Plex (CI)", url: url, timeout: 60,
                      token: ProcessInfo.processInfo.environment["PILOTHOUSE_PLEX_TOKEN"] ?? "")
    }
    static let provider = PlexProvider(config: config, client: PlexClientIdentity(identifier: "pilothouse-tests", deviceName: "Pilothouse tests"))

    static func movie(_ title: String) async throws -> MSItem {
        let libs = try await provider.libraries()
        let movies = try #require(libs.first { $0.type == .movies })
        var q = MSQuery(); q.limit = 50
        let page = try await provider.items(in: movies.id, query: q)
        let found = try #require(page.items.first { $0.title == title }, "no movie titled \(title)")
        return try await provider.item(found.id)
    }

    static func get(_ url: URL, range: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url, timeoutInterval: 60)
        if let range { req.setValue(range, forHTTPHeaderField: "Range") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return (data, resp as! HTTPURLResponse)
    }
}

@Suite("Plex live", .serialized, .enabled(if: PlexLive.enabled))
struct PlexLiveTests {
    let p = PlexLive.provider

    @Test func connection() async throws {
        let info = try await ProviderRegistry.test(PlexLive.config)
        #expect(info.product == "Plex Media Server")
        #expect(!info.version.isEmpty)
        let url = try #require(URL(string: PlexLive.url))
        #expect(await PlexProvider.fingerprint(host: url.host()!, port: url.port ?? 32400))
        #expect(!(await PlexProvider.fingerprint(host: "127.0.0.1", port: 9, timeout: 1)))
        #expect(!(try await p.users()).isEmpty)
        _ = try await p.sessions()
    }

    @Test func librariesAndItems() async throws {
        let libs = try await p.libraries()
        #expect(Set(libs.map(\.type)).isSuperset(of: [.movies, .shows, .music]))
        let movies = try #require(libs.first { $0.type == .movies })
        #expect((movies.itemCount ?? 0) >= 4)

        var q = MSQuery(); q.limit = 2
        let first = try await p.items(in: movies.id, query: q)
        #expect(first.items.count == 2)
        #expect(first.total >= 4)
        q.offset = 2
        let second = try await p.items(in: movies.id, query: q)
        #expect(second.offset == 2)
        #expect(Set(first.items.map(\.id)).isDisjoint(with: second.items.map(\.id)))

        var byAdded = MSQuery(); byAdded.sort = .added; byAdded.ascending = false
        let added = try await p.items(in: movies.id, query: byAdded).items.compactMap(\.addedAt)
        #expect(added == added.sorted(by: >))
        var unwatched = MSQuery(); unwatched.unwatchedOnly = true
        #expect(try await p.items(in: movies.id, query: unwatched).total >= 1)
        var uhd = MSQuery(); uhd.resolution = "4k"
        #expect(try await p.items(in: movies.id, query: uhd).items.map(\.title) == ["Lossless Sample"])
        var decade = MSQuery(); decade.decade = 2000
        #expect(try await p.items(in: movies.id, query: decade).total >= 4)

        _ = try await p.genres(in: movies.id)
        _ = try await p.collections(in: movies.id)
        _ = try await p.playlists()
        let search = try await p.search("Sample", limit: 10)
        #expect(search.contains { $0.kind == .movie })
    }

    @Test func details() async throws {
        let hdr = try await PlexLive.movie("HDR Sample")
        let part = try #require(hdr.media.first?.parts.first)
        let video = try #require(part.video)
        #expect(video.codec == "hevc" && video.bitDepth == 10 && video.dynamicRange == .hdr10)
        #expect(part.audio.map(\.codec) == ["eac3", "ac3"])
        #expect(part.subtitles.map(\.codec) == ["srt"])
        #expect(hdr.chapters.count == 3)

        let lossless = try await PlexLive.movie("Lossless Sample")
        let lp = try #require(lossless.media.first?.parts.first)
        #expect(lp.audio.map(\.codec) == ["truehd", "dts"])
        #expect(lp.subtitles.map(\.codec) == ["ass"])
        #expect(lossless.media.first?.resolutionLabel == "4K")

        _ = try await p.related(to: hdr.id)
        _ = try await p.extras(of: hdr.id)
    }

    @Test func showChildren() async throws {
        let libs = try await p.libraries()
        let shows = try #require(libs.first { $0.type == .shows })
        let show = try #require(try await p.items(in: shows.id, query: MSQuery()).items.first)
        #expect(show.kind == .show)
        #expect(show.leafCount == 6)
        let seasons = try await p.children(of: show.id)
        #expect(seasons.map(\.index) == [1, 2])
        let episodes = try await p.children(of: seasons[0].id)
        #expect(episodes.map(\.episodeCode) == ["S01E01", "S01E02", "S01E03"])
        let ep = try await p.item(episodes[0].id)
        #expect(ep.media.first?.parts.first?.subtitles.first?.isForced == true)
    }

    @Test func homeHubs() async throws {
        let hubs = try await p.homeHubs()
        let recent = hubs.filter { $0.style == .recentlyAdded }
        #expect(!recent.isEmpty)
        #expect(recent.allSatisfy { $0.libraryID != nil })
        #expect(recent.contains { $0.items.contains { $0.kind == .movie } })
    }

    @Test func directPlay() async throws {
        let item = try await PlexLive.movie("Direct Play Sample")
        guard case .direct(let url) = try await p.playbackURL(for: item, options: MSStreamOptions(), capabilities: MSClientCapabilities()) else {
            Issue.record("expected direct play"); return
        }
        #expect(url.path.hasSuffix("/file.mp4"))
        let (data, resp) = try await PlexLive.get(url, range: "bytes=0-1023")
        #expect([200, 206].contains(resp.statusCode))
        #expect(data.count == 1024)
        #expect(String(decoding: data[4..<8], as: UTF8.self) == "ftyp")

        // Sidecar subtitle, preview thumbnails, artwork.
        let sidecar = try #require(item.media.first?.parts.first?.subtitles.first { $0.isExternal })
        let subURL = try #require(p.subtitleURL(sidecar, item: item))
        let (subData, _) = try await PlexLive.get(subURL)
        let track = try #require(SubtitleTrack(data: subData))
        #expect(track.cues.first?.text == "Sidecar subtitle line.")
        let bifURL = try #require(p.trickplayURL(for: item))
        let (bif, _) = try await PlexLive.get(bifURL)
        let archive = try #require(BIFArchive(data: bif))
        #expect(archive.count > 0)
        let img = try #require(p.imageURL(item.thumb, width: 200, height: 300))
        let (imgData, imgResp) = try await PlexLive.get(img)
        #expect(imgResp.statusCode == 200)
        #expect(imgResp.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("image/") == true)
        #expect(imgData.count > 1000)
    }

    /// Fetches the master playlist, its variant and the first segment of an HLS session.
    func fetchFirstSegment(_ master: URL) async throws -> (playlist: String, segment: Data) {
        let (m, mr) = try await PlexLive.get(master)
        #expect(mr.statusCode == 200)
        let masterText = String(decoding: m, as: UTF8.self)
        #expect(masterText.hasPrefix("#EXTM3U"))
        let variantPath = try #require(masterText.split(separator: "\n").first { !$0.hasPrefix("#") && !$0.isEmpty })
        let variant = try #require(URL(string: String(variantPath), relativeTo: master)?.absoluteURL)
        var segmentPath: Substring?
        var playlist = ""
        for _ in 0..<30 where segmentPath == nil {
            let (v, _) = try await PlexLive.get(variant)
            playlist = String(decoding: v, as: UTF8.self)
            segmentPath = playlist.split(separator: "\n").first { !$0.hasPrefix("#") && !$0.isEmpty }
            if segmentPath == nil { try await Task.sleep(for: .milliseconds(500)) }
        }
        let firstSegment = try #require(segmentPath)
        let segment = try #require(URL(string: String(firstSegment), relativeTo: variant)?.absoluteURL)
        let (data, sr) = try await PlexLive.get(segment)
        #expect(sr.statusCode == 200)
        return (playlist, data)
    }

    @Test func hlsRemux() async throws {
        let item = try await PlexLive.movie("HDR Sample")
        var opts = MSStreamOptions()
        opts.startAt = 5
        guard case .hls(let url, let session, .wholeFile) = try await p.playbackURL(for: item, options: opts, capabilities: MSClientCapabilities()) else {
            Issue.record("expected HLS for an MKV"); return
        }
        let d = try #require(p.lastDecision(sessionID: session))
        #expect(d.kind == .directStream)
        #expect(d.videoDecision == "copy")
        #expect(d.audioDecision == "copy")
        #expect(d.audioCodec == "eac3")
        #expect(d.container == "mp4")
        let (playlist, segment) = try await fetchFirstSegment(url)
        #expect(segment.count > 10_000)
        // HEVC travels as fragmented MP4 (AVPlayer drops HEVC video in MPEG-TS).
        #expect(playlist.contains("#EXT-X-MAP:URI="))
        #expect(segment.range(of: Data("moof".utf8)) != nil)
        // The playlist covers the whole file (timeline from 0) and asks the player to start at the offset.
        #expect(playlist.contains("#EXT-X-START:TIME-OFFSET=5"))
        await p.stopTranscode(sessionID: session)
    }

    @Test func hlsAudioConversion() async throws {
        let item = try await PlexLive.movie("Lossless Sample")
        guard case .hls(let url, let session, .wholeFile) = try await p.playbackURL(for: item, options: MSStreamOptions(), capabilities: MSClientCapabilities()) else {
            Issue.record("expected HLS"); return
        }
        let d = try #require(p.lastDecision(sessionID: session))
        #expect(d.videoDecision == "copy")
        #expect(d.audioDecision == "transcode")
        #expect(d.audioCodec == "eac3") // TrueHD → E-AC-3, not AAC
        let segment = try await fetchFirstSegment(url).segment
        #expect(segment.range(of: Data("moof".utf8)) != nil)
        await p.stopTranscode(sessionID: session)
    }

    @Test func hlsTransportStream() async throws {
        let libs = try await p.libraries()
        let shows = try #require(libs.first { $0.type == .shows })
        let show = try #require(try await p.items(in: shows.id, query: MSQuery()).items.first)
        let season = try #require(try await p.children(of: show.id).first)
        let episode = try #require(try await p.children(of: season.id).first)
        // H.264 + FLAC in MKV: remuxed to MPEG-TS, FLAC converted to E-AC-3.
        guard case .hls(let url, let session, .wholeFile) = try await p.playbackURL(for: episode, options: MSStreamOptions(), capabilities: MSClientCapabilities()) else {
            Issue.record("expected HLS"); return
        }
        let d = try #require(p.lastDecision(sessionID: session))
        #expect(d.container == "mpegts")
        #expect(d.videoDecision == "copy")
        #expect(d.audioCodec == "eac3")
        let segment = try await fetchFirstSegment(url).segment
        #expect(segment.first == 0x47) // MPEG-TS sync byte
        await p.stopTranscode(sessionID: session)
    }

    @Test func audioChoiceReachesTheTranscoder() async throws {
        let item = try await PlexLive.movie("HDR Sample")
        let part = try #require(item.media.first?.parts.first)
        let original = try #require(part.audio.first { $0.isSelected } ?? part.audio.first)
        let french = try #require(part.audio.first { $0.codec == "ac3" })
        var opts = MSStreamOptions()
        opts.audioStreamID = french.id
        guard case .hls(_, let session, .wholeFile) = try await p.playbackURL(for: item, options: opts, capabilities: MSClientCapabilities()) else {
            Issue.record("expected HLS"); return
        }
        #expect(p.lastDecision(sessionID: session)?.audioCodec == "ac3")
        await p.stopTranscode(sessionID: session)
        try await p.setStreams(partID: part.id, itemID: item.id, audioStreamID: original.id, subtitleStreamID: nil)
        let restored = try await p.item(item.id)
        #expect(restored.media.first?.parts.first?.audio.first { $0.isSelected }?.id == original.id)
    }

    @Test func watchStateRoundTrip() async throws {
        let item = try await PlexLive.movie("Two Versions Sample")
        try await p.setWatched(item.id, watched: true)
        #expect(try await p.item(item.id).viewCount > 0)
        try await p.setWatched(item.id, watched: false)
        #expect(try await p.item(item.id).viewCount == 0)

        try await p.setRating(item.id, rating: 8)
        #expect(try await p.item(item.id).userRating == 8)
        try await p.setRating(item.id, rating: nil)
        #expect(try await p.item(item.id).userRating == nil)
    }

    @Test func progressReporting() async throws {
        let item = try await PlexLive.movie("Two Versions Sample")
        let session = UUID().uuidString
        try await p.reportProgress(item: item, state: .playing, position: 4, sessionID: session)
        try await p.reportProgress(item: item, state: .paused, position: 8.5, sessionID: session)
        // PMS ignores resume points this early ("premature play progress"), but the session shows up live.
        let live = try await p.sessions().first { $0.item.id == item.id }
        #expect(live?.position == 8.5)
        #expect(live?.state == "paused")
        #expect(live?.decision == "directplay")
        try await p.reportProgress(item: item, state: .stopped, position: 8.5, sessionID: session)
        var gone = false
        for _ in 0..<20 where !gone {
            gone = try await !p.sessions().contains { $0.item.id == item.id && $0.position == 8.5 }
            if !gone { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(gone)
    }

    @Test func eventsAfterScan() async throws {
        let libs = try await p.libraries()
        let movies = try #require(libs.first { $0.type == .movies })
        let stream = p.events()
        let got = Task { () -> MSEvent? in
            for await e in stream {
                if case .libraryUpdated = e { return e }
                if case .itemUpdated = e { return e }
            }
            return nil
        }
        try await Task.sleep(for: .seconds(1)) // let the socket connect
        let item = try await PlexLive.movie("Direct Play Sample")
        try await p.refreshMetadata(item.id)
        try await p.scanLibrary(movies.id)
        let timeout = Task { try await Task.sleep(for: .seconds(45)); got.cancel() }
        let event = await got.value
        timeout.cancel()
        #expect(event != nil, "no websocket event within 45 s of a scan")
    }
}
