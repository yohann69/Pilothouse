import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PilothouseKit

// MARK: - Fixtures

enum JFFixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Resources/jellyfin"),
                               "missing fixture \(name).json")
        return try Data(contentsOf: url)
    }
    static func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try HTTPClient.decode(T.self, from: try data(name), path: name)
    }
    static func item(_ name: String, segments: [JFMediaSegment] = []) throws -> MSItem {
        JellyfinMapper.item(try decode(JFItem.self, name), segments: segments)
    }
    static func provider(_ kind: ServiceKind = .jellyfin, url: String = "http://jf.test:8096") -> JellyfinProvider {
        JellyfinProvider(config: ServiceConfig(kind: kind, url: url, token: "tok123", userID: "user1"))
    }
}

// MARK: - Unit tests (no network)

@Suite("Jellyfin mapping")
struct JellyfinMappingTests {
    @Test func publicInfoFingerprint() throws {
        let info = try JFFixture.decode(JFPublicSystemInfo.self, "system_info_public")
        #expect(info.flavor == .jellyfin)
        #expect(info.Version == "12.4.0")
        #expect(JellyfinFlavor(productName: "Emby Server") == .emby)
        // Captured from emby/embyserver 4.10.2 (no ProductName).
        #expect(try JFFixture.decode(JFPublicSystemInfo.self, "emby_system_info_public").flavor == .emby)
        #expect(JellyfinFlavor(productName: "Plex Media Server") == nil)
    }

    @Test func libraries() throws {
        let r = try JFFixture.decode(JFQueryResult<JFItem>.self, "views")
        let libs = (r.Items ?? []).map(JellyfinMapper.library)
        #expect(libs.map(\.title) == ["Movies", "Music", "TV Shows"])
        #expect(libs.map(\.type) == [.movies, .music, .shows])
    }

    @Test func hdrRemuxMovie() throws {
        let item = try JFFixture.item("movie_hdr_remux")
        #expect(item.kind == .movie)
        #expect(item.year == 2002)
        #expect(abs((item.duration ?? 0) - 20.02) < 0.01) // RunTimeTicks ÷ 10^7
        #expect(item.thumb?.hasPrefix("474d15a2d92ad300f0c140562e768059/Primary?tag=") == true)
        let media = try #require(item.media.first)
        #expect(media.container == "mkv")
        #expect(media.resolutionLabel == "1080p")
        #expect(media.dynamicRange == .hdr10)
        let part = try #require(media.parts.first)
        let video = try #require(part.video)
        #expect(video.codec == "hevc")
        #expect(video.profile == "Main 10")
        #expect(video.bitDepth == 10)
        #expect(abs((video.frameRate ?? 0) - 23.976) < 0.01)
        #expect(part.audio.map(\.codec) == ["eac3", "ac3"])
        #expect(part.audio[0].channels == 6)
        #expect(part.audio[0].isDefault && part.audio[0].isSelected)
        #expect(part.audio[1].languageCode == "fra")
        #expect(part.audio[0].displayTitle.contains("Dolby Digital+"))
        let sub = try #require(part.subtitles.first)
        #expect(sub.codec == "srt") // "subrip" normalized
        #expect(sub.id == "3" && sub.index == 3)
        #expect(!sub.isImageSubtitle)
        #expect(item.chapters.map(\.title) == ["Opening", "Middle", "Ending"])
        #expect(abs(item.chapters[1].start - 6.666) < 0.01)
        #expect(item.markers.isEmpty)
    }

    @Test func losslessMovie() throws {
        let item = try JFFixture.item("movie_lossless")
        let media = try #require(item.media.first)
        #expect(media.resolutionLabel == "4K")
        #expect(media.dynamicRange == .sdr)
        let part = try #require(media.parts.first)
        #expect(part.audio.map(\.codec) == ["truehd", "dts"])
        #expect(part.audio[1].profile == "DTS")
        #expect(part.subtitles.map(\.codec) == ["ass"])
    }

    @Test func episodeHierarchy() throws {
        let ep = try JFFixture.item("episode")
        #expect(ep.kind == .episode)
        #expect(ep.episodeCode == "S01E01")
        #expect(ep.grandparentTitle == "Sample Show")
        #expect(ep.parentID == "2cfa406c2436b55ad3d2d334d21595c0")
        #expect(ep.grandparentID == "2a23343251e567cb1212cb25711056a0")
        let part = try #require(ep.media.first?.parts.first)
        #expect(part.audio.first?.codec == "flac")
        #expect(part.subtitles.first?.isForced == true)
        #expect(part.subtitles.first?.languageCode == "eng")
        #expect(!ep.isWatched)
    }

    @Test func seasonsAndSeries() throws {
        let r = try JFFixture.decode(JFQueryResult<JFItem>.self, "seasons")
        let seasons = (r.Items ?? []).map { JellyfinMapper.item($0) }
        #expect(seasons.map(\.index) == [1, 2])
        #expect(seasons.allSatisfy { $0.kind == .season && $0.leafCount == 3 && $0.viewedLeafCount == 0 })
        let series = try JFFixture.item("series")
        #expect(series.kind == .show)
        #expect(series.viewedLeafCount == 0 || series.leafCount == nil)
        let eps = try JFFixture.decode(JFQueryResult<JFItem>.self, "episodes")
        #expect(eps.Items?.count == 3)
    }

    @Test func libraryPage() throws {
        let r = try JFFixture.decode(JFQueryResult<JFItem>.self, "movies_page")
        let items = (r.Items ?? []).map { JellyfinMapper.item($0, libraryID: "lib") }
        #expect(r.TotalRecordCount == 5)
        #expect(items.allSatisfy { $0.kind == .movie && $0.libraryID == "lib" && !$0.media.isEmpty })
        var q = MSQuery()
        q.hdrOnly = true
        #expect(items.filter { JellyfinProvider.matches($0, q) }.map(\.title) == ["HDR Remux"])
        q = MSQuery()
        q.resolution = "4k"
        #expect(items.filter { JellyfinProvider.matches($0, q) }.map(\.title) == ["Lossless"])
    }

    @Test func embyMovie() throws {
        let item = try JFFixture.item("emby_movie")
        #expect(item.ids.tmdb == 550 && item.ids.imdb == "tt0137523")
        #expect(item.resumePosition == 600)
        #expect(item.userRating == 10) // favourite
        #expect(item.logo == "9001/Logo?tag=l1")
        #expect(item.art == "9001/Backdrop/0?tag=b1")
        let media = try #require(item.media.first)
        #expect(media.id == "mediasource_9001")
        #expect(media.bitrate == 45000)
        #expect(media.dynamicRange == .dolbyVision)
        #expect(media.hasAtmos)
        let part = try #require(media.parts.first)
        #expect(part.streams.count == 5) // EmbeddedImage dropped
        #expect(part.audio.first?.isSelected == true)
        let pgs = try #require(part.subtitles.first)
        #expect(pgs.isImageSubtitle && pgs.isForced)
        let sdh = part.subtitles[1]
        #expect(sdh.isExternal && sdh.isHearingImpaired)
        #expect(sdh.externalURLPath == "/Videos/9001/mediasource_9001/Subtitles/4/0/Stream.srt")
        #expect(item.markers == [MSMarker(type: .intro, start: 30, end: 90, title: "Intro"),
                                 MSMarker(type: .credits, start: 7000, end: 7200, title: "Credits")])
        #expect(item.chapters.map(\.title) == ["Chapter 1", "Chapter 2"])
    }

    @Test func mediaSegmentsBecomeMarkers() throws {
        let segs = [JFMediaSegment(Id: "1", ItemId: "x", Type: "Outro", StartTicks: 1_500_000_000, EndTicks: 1_800_000_000),
                    JFMediaSegment(Id: "2", ItemId: "x", Type: "Intro", StartTicks: 100_000_000, EndTicks: 600_000_000),
                    JFMediaSegment(Id: "3", ItemId: "x", Type: "Recap", StartTicks: 0, EndTicks: 10)]
        let item = try JFFixture.item("movie_hdr_remux", segments: segs)
        #expect(item.markers.map(\.type) == [.intro, .credits])
        #expect(item.markers[0].start == 10 && item.markers[0].end == 60)
    }

    @Test func websocketMessages() throws {
        let all = try JSONCoding.decoder.decode([JSONValue].self, from: try JFFixture.data("ws_messages"))
        let events = try all.map { try JellyfinMapper.events(from: JSONCoding.encoder.encode($0)) }
        #expect(events[0] == [.itemAdded(id: "a1"), .itemUpdated(id: "u1"), .itemUpdated(id: "u2"), .itemRemoved(id: "r1"),
                              .libraryUpdated(libraryID: "f137a2dd21bbc1b99aa5c0f6bf02a805")])
        #expect(events[1] == [.itemUpdated(id: "item42"), .playbackProgress(itemID: "item42", position: 123.45)])
        #expect(events[2] == [.itemAdded(id: "e1"), .libraryUpdated(libraryID: nil)])
        #expect(events[3] == [.sessionsChanged])
        #expect(events[4].isEmpty)
    }

    @Test func users() {
        let u = JellyfinMapper.user(JFUser(Id: "abc", Name: "Test", PrimaryImageTag: "t", HasPassword: true,
                                           Policy: JFUserPolicy(IsAdministrator: true)))
        #expect(u.thumb == "Users/abc/Images/Primary?tag=t" && u.isAdmin && u.requiresPIN)
    }

    @Test func sessions() throws {
        let all = try JFFixture.decode([JFSessionInfo].self, "sessions").compactMap(JellyfinMapper.session)
        #expect(all.count == 2, "sessions without a NowPlayingItem are idle clients")
        let direct = all[0]
        #expect(direct.id == "sess-direct" && direct.user == "alice" && direct.player == "Firefox")
        #expect(direct.userThumb == "Users/u1/Images/Primary?tag=tag1")
        #expect(direct.device == "Jellyfin Web 10.10.3")
        #expect(direct.isPaused && direct.decision == "directplay" && direct.videoDecision == "directplay")
        #expect(direct.progress == 0.25 && direct.isLocal == true && direct.transcodeReasons.isEmpty)
        let tc = all[1]
        #expect(tc.decision == "transcode" && tc.isTranscoding && !tc.isPaused)
        #expect(tc.videoDecision == "transcode" && tc.audioDecision == "copy" && tc.containerDecision == "transcode")
        #expect(tc.transcodeReasons == ["Video codec not supported", "Container bitrate exceeds limit"])
        #expect(tc.bandwidthKbps == 8000 && tc.isLocal == false)
        #expect(tc.item.episodeCode == "S01E01" && tc.item.grandparentTitle == "Sample Show")
    }

    @Test func transcodeReasonsAsString() {
        #expect(JellyfinMapper.transcodeReasons(.string("AudioCodecNotSupported, ContainerNotSupported"))
                == ["Audio codec not supported", "Container not supported"])
        #expect(JellyfinMapper.transcodeReasons(nil).isEmpty)
    }

    @Test func history() throws {
        let r = try JFFixture.decode(JFQueryResult<JFItem>.self, "history")
        let entries = JellyfinProvider.historyEntries((r.Items ?? []).map { JellyfinMapper.item($0) })
        #expect(entries.count == 2, "items without a real play date are skipped")
        #expect(entries[0].item.kind == .episode && entries[0].item.grandparentID == "s1")
        #expect(entries[0].viewedAt == ISO8601DateFormatter().date(from: "2026-11-26T20:15:00Z"))
        #expect(entries[1].item.ids.tmdb == 550 && entries[1].item.genres == ["Drama"] && entries[1].item.duration == 6000)
        #expect(entries[0].viewedAt > entries[1].viewedAt)
    }
}

@Suite("Jellyfin provider (offline)")
struct JellyfinProviderOfflineTests {
    @Test func authHeaders() {
        let jf = JellyfinAuth.headers(flavor: .jellyfin, deviceID: "dev", token: "tok", userID: "u")
        let auth = jf["Authorization"] ?? ""
        #expect(auth.hasPrefix("MediaBrowser Client=\"Pilothouse\", Device=\"Mac\", DeviceId=\"dev\", Version=\""))
        #expect(auth.hasSuffix("Token=\"tok\""))
        #expect(jf["X-Emby-Token"] == nil)
        let emby = JellyfinAuth.headers(flavor: .emby, deviceID: "dev", token: "tok", userID: "u")
        #expect(emby["X-Emby-Token"] == "tok")
        #expect(emby["X-Emby-Authorization"]?.contains("UserId=\"u\"") == true)
        #expect(emby["X-Emby-Authorization"]?.contains("Token=") == false)
    }

    @Test func embyPrefix() {
        let plain = JFFixture.provider(.emby, url: "http://emby.test:8096")
        #expect(plain.prefix == "/emby")
        let already = JFFixture.provider(.emby, url: "http://emby.test:8096/emby")
        #expect(already.prefix == "")
        #expect(JFFixture.provider().prefix == "")
    }

    @Test func imageURLs() {
        let p = JFFixture.provider()
        #expect(p.imageURL("abc/Primary?tag=t1", width: 400, height: 600)?.absoluteString
                == "http://jf.test:8096/Items/abc/Images/Primary?tag=t1&maxWidth=400&maxHeight=600&quality=90")
        #expect(p.imageURL("abc/Backdrop/0?tag=b", width: 1920, height: nil)?.absoluteString
                == "http://jf.test:8096/Items/abc/Images/Backdrop/0?tag=b&maxWidth=1920&quality=90")
        #expect(p.imageURL("Users/u/Images/Primary?tag=x", width: 200, height: 200)?.path == "/Users/u/Images/Primary")
        #expect(p.imageURL(nil, width: 10, height: nil) == nil)
        let e = JFFixture.provider(.emby, url: "http://emby.test:8096")
        #expect(e.imageURL("abc/Primary?tag=t1", width: 100, height: nil)?.path == "/emby/Items/abc/Images/Primary")
    }

    @Test func streamAndSubtitleURLs() throws {
        let p = JFFixture.provider()
        let item = try JFFixture.item("movie_hdr_remux")
        let sub = try #require(item.media.first?.parts.first?.subtitles.first)
        let url = try #require(p.subtitleURL(sub, item: item))
        #expect(url.absoluteString == "http://jf.test:8096/Videos/474d15a2d92ad300f0c140562e768059/474d15a2d92ad300f0c140562e768059/Subtitles/3/Stream.srt?ApiKey=tok123")
        let emby = JFFixture.provider(.emby)
        let embyItem = try JFFixture.item("emby_movie")
        let parts = try #require(embyItem.media.first?.parts.first)
        #expect(emby.subtitleURL(parts.subtitles[0], item: embyItem) == nil) // PGS
        #expect(emby.subtitleURL(parts.subtitles[1], item: embyItem)?.absoluteString
                == "http://jf.test:8096/emby/Videos/9001/mediasource_9001/Subtitles/4/0/Stream.srt?api_key=tok123")
        #expect(p.trickplayURL(for: item) == nil)
        #expect(p.absoluteURL("/videos/x/master.m3u8?MediaSourceId=y&ApiKey=k")?.absoluteString
                == "http://jf.test:8096/videos/x/master.m3u8?MediaSourceId=y&ApiKey=k")
        #expect(p.absoluteURL("/videos/x/master.m3u8?a=b")?.absoluteString == "http://jf.test:8096/videos/x/master.m3u8?a=b&ApiKey=tok123")
        #expect(p.socketURL()?.absoluteString == "ws://jf.test:8096/socket?deviceId=\(p.deviceID)&ApiKey=tok123")
        #expect(emby.socketURL()?.path == "/emby/embywebsocket")
        #expect(JellyfinProvider.mediaPlaylist("/videos/x/master.m3u8?a=1") == "/videos/x/main.m3u8?a=1")
        #expect(JellyfinProvider.mediaPlaylist("/Videos/x/stream.mp4?a=1") == "/Videos/x/stream.mp4?a=1")
    }

    @Test func musicLevelQuery() {
        var q = MSQuery()
        func types(_ t: MSLibraryType) -> String? {
            Dictionary(JellyfinProvider.itemsQuery(libraryID: "L", type: t, query: q), uniquingKeysWith: { a, _ in a })["IncludeItemTypes"]
        }
        #expect(types(.music) == "MusicAlbum")
        q.musicLevel = .artists; #expect(types(.music) == "MusicArtist")
        q.musicLevel = .tracks; #expect(types(.music) == "Audio")
        #expect(types(.movies) == "Movie")
    }

    @Test func itemsQuery() {
        var q = MSQuery()
        q.sort = .added
        q.ascending = false
        q.unwatchedOnly = true
        q.genre = "Drama"
        q.decade = 1990
        q.offset = 40
        q.limit = 20
        let p = Dictionary(JellyfinProvider.itemsQuery(libraryID: "L", type: .movies, query: q), uniquingKeysWith: { a, _ in a })
        #expect(p["ParentId"] == "L" && p["Recursive"] == "true" && p["IncludeItemTypes"] == "Movie")
        #expect(p["SortBy"] == "DateCreated,SortName" && p["SortOrder"] == "Descending")
        #expect(p["Filters"] == "IsUnplayed" && p["Genres"] == "Drama")
        #expect(p["Years"]?.hasPrefix("1990,1991") == true && p["Years"]?.hasSuffix("1999") == true)
        #expect(p["StartIndex"] == "40" && p["Limit"] == "20" && p["EnableTotalRecordCount"] == "true")
        #expect(p["Fields"]?.contains("MediaSources") == true && p["Fields"]?.contains("ProviderIds") == true)
    }

    @Test func deviceProfile() throws {
        let caps = MSClientCapabilities()
        let strict = JellyfinDeviceProfile.build(caps, maxBitrate: 1_000_000, burnSubtitles: false, allowVideoTranscode: false)
        let direct = try #require(strict["DirectPlayProfiles"]?[0])
        #expect(direct["Container"]?.stringValue == "mp4,mov,m4v")
        #expect(direct["VideoCodec"]?.stringValue == "h264,hevc")
        #expect(direct["AudioCodec"]?.stringValue?.contains("eac3") == true)
        let hls = try #require(strict["TranscodingProfiles"]?[0])
        #expect(hls["Protocol"]?.stringValue == "hls" && hls["Container"]?.stringValue == "mp4")
        #expect(hls["VideoCodec"]?.stringValue == "hevc,h264")
        #expect(hls["AudioCodec"]?.stringValue == "eac3,ac3,aac")
        #expect(hls["EnableVideoTranscoding"] == .bool(false))
        let subs = strict["SubtitleProfiles"]?.arrayValue ?? []
        #expect(subs.contains { $0["Format"]?.stringValue == "srt" && $0["Method"]?.stringValue == "External" })
        #expect(!subs.contains { $0["Method"]?.stringValue == "Encode" })
        let loose = JellyfinDeviceProfile.build(caps, maxBitrate: 1_000_000, burnSubtitles: true, allowVideoTranscode: true)
        #expect(loose["TranscodingProfiles"]?[0]?["EnableVideoTranscoding"] == nil)
        #expect((loose["SubtitleProfiles"]?.arrayValue ?? []).contains { $0["Method"]?.stringValue == "Encode" })
        #expect(JellyfinDeviceProfile.transcodeReasons(in: "/videos/a/master.m3u8?x=1&TranscodeReasons=ContainerNotSupported,AudioCodecNotSupported")
                == ["ContainerNotSupported", "AudioCodecNotSupported"])
    }
}

// MARK: - Live tests against a throwaway server (Scripts/ci/jellyfin-test-server.sh up)

enum JFLive {
    static let env = ProcessInfo.processInfo.environment
    static func url(_ flavor: JellyfinFlavor) -> String? {
        let v = env["PILOTHOUSE_\(flavor.rawValue.uppercased())_URL"] ?? ""
        return v.isEmpty ? nil : v
    }
    static var jellyfin: Bool { url(.jellyfin) != nil }
    static var emby: Bool { url(.emby) != nil }

    static func provider(_ flavor: JellyfinFlavor) async throws -> JellyfinProvider {
        let p = "PILOTHOUSE_\(flavor.rawValue.uppercased())"
        var config = ServiceConfig(kind: flavor.kind, url: try #require(url(flavor)), timeout: 60)
        let creds = try await JellyfinAuth.authenticate(config, username: env[p + "_USER"] ?? "pilothouse-test",
                                                        password: env[p + "_PASSWORD"] ?? "")
        config.token = creds.token
        config.userID = creds.userID
        return JellyfinProvider(config: config)
    }

    static func fetch(_ url: URL, range: Bool = false) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        if range { req.setValue("bytes=0-65535", forHTTPHeaderField: "Range") }
        let (d, r) = try await URLSession.shared.data(for: req)
        return (d, try #require(r as? HTTPURLResponse))
    }

    /// Resolves an HLS master playlist to its first media segment and downloads it.
    static func firstSegment(of master: URL) async throws -> (variant: String, segment: Data) {
        let (m, mr) = try await fetch(master)
        #expect(mr.statusCode == 200)
        let mText = String(decoding: m, as: UTF8.self)
        #expect(mText.hasPrefix("#EXTM3U"))
        var variantURL = master
        var vText = mText
        if mText.contains("#EXT-X-STREAM-INF") {
            let variantLine = try #require(mText.split(separator: "\n").first { !$0.hasPrefix("#") && !$0.isEmpty })
            variantURL = try #require(URL(string: String(variantLine), relativeTo: master)?.absoluteURL)
            let (v, vr) = try await fetch(variantURL)
            #expect(vr.statusCode == 200)
            vText = String(decoding: v, as: UTF8.self)
        }
        var lines = vText.split(separator: "\n").map(String.init)
        // fMP4: fetch the init segment first when present.
        if let mapLine = lines.first(where: { $0.hasPrefix("#EXT-X-MAP:") }),
           let r = mapLine.range(of: "URI=\""), let end = mapLine[r.upperBound...].firstIndex(of: "\"") {
            let initURL = try #require(URL(string: String(mapLine[r.upperBound..<end]), relativeTo: variantURL)?.absoluteURL)
            let (i, ir) = try await fetch(initURL)
            #expect(ir.statusCode == 200 && !i.isEmpty)
        }
        lines = lines.filter { !$0.hasPrefix("#") && !$0.isEmpty }
        let firstLine = try #require(lines.first)
        let segURL = try #require(URL(string: firstLine, relativeTo: variantURL)?.absoluteURL)
        let (s, sr) = try await fetch(segURL)
        #expect(sr.statusCode == 200)
        return (vText, s)
    }
}

@Suite("Jellyfin live", .serialized, .enabled(if: JFLive.jellyfin))
struct JellyfinLiveTests {
    @Test func publicInfoAndUsers() async throws {
        let config = ServiceConfig(kind: .jellyfin, url: try #require(JFLive.url(.jellyfin)))
        let info = try await JellyfinAuth.publicInfo(config)
        #expect(info.flavor == .jellyfin)
        let url = try #require(URL(string: config.url))
        #expect(await JellyfinAuth.fingerprint(host: url.host() ?? "", port: url.port ?? 8096) == .jellyfin)
        let p = try await JFLive.provider(.jellyfin)
        let connection = try await ProviderRegistry.test(p.config)
        #expect(connection.product == "Jellyfin" && !connection.version.isEmpty)
        let users = try await p.users()
        #expect(users.contains { $0.isAdmin })
        _ = try await JellyfinAuth.quickConnectEnabled(config)
    }

    @Test func quickConnectInitiate() async throws {
        let config = ServiceConfig(kind: .jellyfin, url: try #require(JFLive.url(.jellyfin)))
        guard try await JellyfinAuth.quickConnectEnabled(config) else { return }
        let qc = try await JellyfinAuth.quickConnectInitiate(config)
        #expect(qc.code.count >= 6 && !qc.secret.isEmpty)
        #expect(try await JellyfinAuth.quickConnectIsAuthorized(config, secret: qc.secret) == false)
    }

    @Test func browseAndDetails() async throws {
        let p = try await JFLive.provider(.jellyfin)
        let libs = try await p.libraries()
        let movies = try #require(libs.first { $0.type == .movies })
        let shows = try #require(libs.first { $0.type == .shows })
        #expect(libs.contains { $0.type == .music })

        let page = try await p.items(in: movies.id, query: MSQuery())
        #expect(page.total >= 4 && page.items.count >= 4)
        var hdr = MSQuery(); hdr.hdrOnly = true
        #expect(try await p.items(in: movies.id, query: hdr).items.map(\.title).contains("HDR Remux"))

        let remuxID = try #require(page.items.first { $0.title.hasPrefix("HDR Remux") }?.id)
        let remux = try await p.item(remuxID)
        let rp = try #require(remux.media.first?.parts.first)
        #expect(rp.video?.codec == "hevc" && rp.video?.bitDepth == 10 && rp.video?.dynamicRange == .hdr10)
        #expect(rp.audio.map(\.codec) == ["eac3", "ac3"])
        #expect(rp.subtitles.map(\.codec) == ["srt"])
        #expect(remux.chapters.count == 3)

        let lossless = try await p.item(try #require(page.items.first { $0.title.hasPrefix("Lossless") }?.id))
        let lp = try #require(lossless.media.first?.parts.first)
        #expect(lp.audio.map(\.codec) == ["truehd", "dts"])
        #expect(lp.subtitles.map(\.codec) == ["ass"])
        #expect(lossless.media.first?.resolutionLabel == "4K")

        // Text subtitle sidecar.
        let srt = try await JFLive.fetch(try #require(p.subtitleURL(rp.subtitles[0], item: remux)))
        #expect(srt.1.statusCode == 200 && String(decoding: srt.0, as: UTF8.self).contains("Hello from the test subtitles"))
        let ass = try await JFLive.fetch(try #require(p.subtitleURL(lp.subtitles[0], item: lossless)))
        #expect(ass.1.statusCode == 200 && String(decoding: ass.0, as: UTF8.self).contains("Styled ASS subtitle"))

        // Seasons and episodes.
        let showPage = try await p.items(in: shows.id, query: MSQuery())
        let show = try #require(showPage.items.first)
        #expect(show.kind == .show)
        let seasons = try await p.children(of: show.id)
        #expect(seasons.map(\.index) == [1, 2])
        let eps = try await p.children(of: seasons[0].id)
        #expect(eps.count == 3 && eps.map(\.episodeCode) == ["S01E01", "S01E02", "S01E03"])
        #expect(eps[0].media.first?.parts.first?.subtitles.first?.isForced == true)

        // Music.
        let music = try #require(libs.first { $0.type == .music })
        let albums = try await p.items(in: music.id, query: MSQuery()).items
        let tracks = try await p.children(of: try #require(albums.first).id)
        #expect(tracks.count == 3 && tracks.allSatisfy { $0.kind == .track })

        // Other browsing endpoints answer.
        let hubs = try await p.homeHubs()
        #expect(hubs.contains { $0.style == .recentlyAdded })
        #expect(try await p.search("Sample", limit: 20).count >= 1)
        _ = try await p.related(to: remuxID)
        _ = try await p.extras(of: remuxID)
        _ = try await p.collections(in: movies.id)
        _ = try await p.playlists()
        _ = try await p.genres(in: movies.id)
        _ = try await p.sessions()

        // Image fetch.
        let img = try await JFLive.fetch(try #require(p.imageURL(remux.thumb, width: 300, height: 450)))
        #expect(img.1.statusCode == 200 && (img.1.value(forHTTPHeaderField: "Content-Type") ?? "").hasPrefix("image/"))
    }

    @Test func playbackDecisions() async throws {
        let p = try await JFLive.provider(.jellyfin)
        let movies = try #require(try await p.libraries().first { $0.type == .movies })
        let page = try await p.items(in: movies.id, query: MSQuery())
        let caps = MSClientCapabilities()

        // MP4 H.264/AAC → direct play.
        let direct = try await p.item(try #require(page.items.first { $0.title.hasPrefix("Direct Play") }?.id))
        guard case .direct(let durl) = try await p.playbackURL(for: direct, options: MSStreamOptions(), capabilities: caps) else {
            Issue.record("expected direct play"); return
        }
        let head = try await JFLive.fetch(durl, range: true)
        #expect([200, 206].contains(head.1.statusCode) && head.0.count > 1000)

        // MKV HEVC + E-AC-3 + SRT → HLS remux (video copied).
        let remux = try await p.item(try #require(page.items.first { $0.title.hasPrefix("HDR Remux") }?.id))
        guard case .hls(let hurl, let sid, .wholeFile) = try await p.playbackURL(for: remux, options: MSStreamOptions(), capabilities: caps) else {
            Issue.record("expected HLS remux"); return
        }
        #expect(!sid.isEmpty)
        let q = hurl.query ?? ""
        #expect(q.contains("ApiKey=") || q.contains("api_key="))
        let (variant, segment) = try await JFLive.firstSegment(of: hurl)
        #expect(segment.count > 1000)
        #expect(hurl.path.hasSuffix("/main.m3u8"), "video transcoding not allowed: pinned to the stream-copy playlist")
        #expect(variant.contains("#EXT-X-MAP"), "fMP4 segments")
        try await p.reportProgress(item: remux, state: .playing, position: 0, sessionID: sid)
        let live = try #require(try await p.sessions().first { $0.item.id == remux.id })
        #expect(live.decision == "copy", "server should copy the video stream (TranscodingInfo.IsVideoDirect)")
        try await p.reportProgress(item: remux, state: .stopped, position: 1, sessionID: sid)
        await p.stopTranscode(sessionID: sid)

        // Resuming at 10 s: Jellyfin's VOD playlists always span the whole item (StartTimeTicks only tells ffmpeg where
        // to begin), so the player has to seek to `startAt` inside the stream. Locked in here; see the provider docs.
        var resume = MSStreamOptions()
        resume.startAt = 10
        if case .hls(let rurl, let rsid, .wholeFile) = try await p.playbackURL(for: remux, options: resume, capabilities: caps) {
            let (rv, _) = try await JFLive.firstSegment(of: rurl)
            let total = rv.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }
                .compactMap { Double($0.dropFirst(8).split(separator: ",").first ?? "") }.reduce(0, +)
            #expect(abs(total - (remux.duration ?? 0)) < 1, "playlist covers the whole item")
            await p.stopTranscode(sessionID: rsid)
        }

        // TrueHD + DTS + 4K HEVC with no video transcode allowed: remux with converted audio (or a clear error).
        let lossless = try await p.item(try #require(page.items.first { $0.title.hasPrefix("Lossless") }?.id))
        var opts = MSStreamOptions()
        opts.audioStreamID = lossless.media.first?.parts.first?.audio.last?.id // DTS
        do {
            let r = try await p.playbackURL(for: lossless, options: opts, capabilities: caps)
            if case .hls(let u, let s, .wholeFile) = r {
                #expect(u.query?.contains("AudioStreamIndex=2") == true)
                await p.stopTranscode(sessionID: s)
            }
        } catch let e as JellyfinError {
            Issue.record("lossless remux refused: \(e)")
        }
    }

    @Test func historyAndStopSession() async throws {
        let p = try await JFLive.provider(.jellyfin)
        let movies = try #require(try await p.libraries().first { $0.type == .movies })
        let item = try #require(try await p.items(in: movies.id, query: MSQuery()).items.first)
        try await p.setWatched(item.id, watched: true)
        let history = try await p.history(limit: 50)
        let hit = try #require(history.first { $0.item.id == item.id }, "a played movie shows up in history")
        #expect(hit.viewedAt.timeIntervalSinceNow > -600)
        try await p.setWatched(item.id, watched: false)

        // Stopping our own reported session: the server accepts the command (no remote-controllable player is attached).
        try await p.reportProgress(item: item, state: .playing, position: 2, sessionID: "stop-test")
        if let live = try await p.sessions().first(where: { $0.item.id == item.id }) {
            try await p.stopSession(live, reason: "Test over")
        }
        try await p.reportProgress(item: item, state: .stopped, position: 3, sessionID: "stop-test")
    }

    @Test func watchStateAndProgress() async throws {
        let p = try await JFLive.provider(.jellyfin)
        let movies = try #require(try await p.libraries().first { $0.type == .movies })
        let page = try await p.items(in: movies.id, query: MSQuery())
        let item = try await p.item(try #require(page.items.first { $0.title.hasPrefix("Direct Play") }?.id))

        try await p.setWatched(item.id, watched: true)
        #expect(try await p.item(item.id).isWatched)
        try await p.setWatched(item.id, watched: false)
        #expect(try await !p.item(item.id).isWatched)

        try await p.setRating(item.id, rating: 8)
        #expect(try await p.item(item.id).userRating == 10)
        try await p.setRating(item.id, rating: nil)
        try await p.setStreams(partID: item.media[0].id, itemID: item.id, audioStreamID: "1", subtitleStreamID: nil)

        guard case .direct = try await p.playbackURL(for: item, options: MSStreamOptions(), capabilities: MSClientCapabilities()) else {
            Issue.record("expected direct play"); return
        }
        try await p.reportProgress(item: item, state: .playing, position: 2, sessionID: "client-session")
        try await p.reportProgress(item: item, state: .paused, position: 6, sessionID: "client-session")
        let playing = try #require(try await p.sessions().first { $0.item.id == item.id })
        #expect(playing.state == "paused" && abs(playing.position - 6) < 0.5 && playing.decision == "directplay")
        try await p.reportProgress(item: item, state: .stopped, position: 7, sessionID: "client-session")
        // Jellyfin keeps no resume point for items shorter than MinResumeDurationSeconds (300 s), so check the session ended.
        #expect(try await !p.sessions().contains { $0.item.id == item.id })
    }

    @Test func websocketEventAfterRefresh() async throws {
        let p = try await JFLive.provider(.jellyfin)
        let movies = try #require(try await p.libraries().first { $0.type == .movies })
        // An item no earlier test touched, so the event can only come from this test's change.
        let target = try #require(try await p.items(in: movies.id, query: MSQuery()).items.first { $0.title.hasPrefix("Lossless") })
        let received = await withTaskGroup(of: MSEvent?.self) { group in
            group.addTask {
                for await e in p.events() {
                    if e == .itemUpdated(id: target.id) { return e }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2)) // let the socket connect
                // A user-data change is the fastest server push; a metadata refresh follows.
                try? await p.setWatched(target.id, watched: true)
                try? await p.refreshMetadata(target.id)
                try? await Task.sleep(for: .seconds(30))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        try await p.setWatched(target.id, watched: false)
        #expect(received != nil, "no WebSocket event within 30 s")
        try await p.scanLibrary(movies.id)
    }
}

@Suite("Emby live", .serialized, .enabled(if: JFLive.emby))
struct EmbyLiveTests {
    @Test func browseAndPlay() async throws {
        let p = try await JFLive.provider(.emby)
        let info = try await p.serverInfo()
        #expect(info.product == "Emby")
        let libs = try await p.libraries()
        let movies = try #require(libs.first { $0.type == .movies })
        let page = try await p.items(in: movies.id, query: MSQuery())
        #expect(page.items.count >= 4)
        let remux = try await p.item(try #require(page.items.first { $0.title.hasPrefix("HDR Remux") }?.id))
        #expect(remux.media.first?.parts.first?.audio.map(\.codec) == ["eac3", "ac3"])
        let direct = try await p.item(try #require(page.items.first { $0.title.hasPrefix("Direct Play") }?.id))
        guard case .direct(let u) = try await p.playbackURL(for: direct, options: MSStreamOptions(), capabilities: MSClientCapabilities()) else {
            Issue.record("expected direct play"); return
        }
        #expect(try await JFLive.fetch(u, range: true).1.statusCode < 300)
        try await p.setWatched(direct.id, watched: true)
        #expect(try await p.item(direct.id).isWatched)
        try await p.setWatched(direct.id, watched: false)
    }
}
