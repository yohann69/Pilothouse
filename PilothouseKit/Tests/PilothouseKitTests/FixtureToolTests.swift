import Foundation
import Testing
@testable import PilothouseFixtures
@testable import PilothouseKit

/// Where the committed datasets live (`PilothouseKit/Fixtures`).
enum FixturePaths {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
    static func dataset(_ name: String) -> URL { root.appendingPathComponent(name) }
}

@Suite("Fixture catalog")
struct SyntheticCatalogTests {
    @Test func sizeAndUniqueness() {
        #expect(SyntheticCatalog.movies.count >= 60)
        #expect(SyntheticCatalog.series.count >= 25)
        #expect(Set(SyntheticCatalog.movies.map(\.tmdbId)).count == SyntheticCatalog.movies.count)
        #expect(Set(SyntheticCatalog.series.map(\.tmdbId)).count == SyntheticCatalog.series.count)
        #expect(Set(SyntheticCatalog.series.map(\.tvdbId)).count == SyntheticCatalog.series.count)
    }

    @Test func idsLookValid() {
        let imdb = /^tt\d{7,8}$/
        for m in SyntheticCatalog.movies {
            #expect(m.imdbId.wholeMatch(of: imdb) != nil, "\(m.title)")
            #expect(m.tmdbId > 0 && m.year > 1900 && m.posterPath.hasPrefix("/"))
        }
        for s in SyntheticCatalog.series {
            #expect(s.imdbId.wholeMatch(of: imdb) != nil, "\(s.title)")
            #expect(s.tvdbId > 0 && s.tmdbId > 0)
        }
        // Spot checks of well-known public ids.
        #expect(SyntheticCatalog.movies.first { $0.title == "The Matrix" }?.tmdbId == 603)
        #expect(SyntheticCatalog.movies.first { $0.title == "Fight Club" }?.imdbId == "tt0137523")
    }

    @Test func overviewsAreGeneric() {
        for m in SyntheticCatalog.movies { #expect(m.overview.hasSuffix("Synthetic fixture entry.")) }
        for s in SyntheticCatalog.series { #expect(s.overview.hasSuffix("Synthetic fixture entry.")) }
    }
}

@Suite("Fixture anonymizer")
struct AnonymizerTests {
    static let key = "0123456789abcdef0123456789abcdef"

    /// A tiny raw recording full of personal data, shaped like the real APIs.
    static func raw() -> [FixtureKind: Anonymizer.Routes] {
        func r(_ path: String, _ query: String = "", _ json: String) -> (Route, Data) {
            (Route(path: path, query: query, body: ""), Data(json.utf8))
        }
        let movie = """
        [{"id": 7, "title": "My Secret Home Video", "originalTitle": "My Secret Home Video", "sortTitle": "my secret home video",
          "cleanTitle": "mysecrethomevideo", "titleSlug": "my-secret-home-video-424242", "year": 2011, "tmdbId": 424242,
          "imdbId": "tt9999999", "overview": "Private plot written by jane.doe@mail.example", "path": "/home/janedoe/movies/My Secret Home Video (2011)",
          "rootFolderPath": "/home/janedoe/movies", "hasFile": true, "monitored": true, "studio": "Doe Films",
          "images": [{"coverType": "poster", "url": "/MediaCover/7/poster.jpg", "remoteUrl": "http://192.168.1.20:7878/poster.jpg?apikey=\(key)"}],
          "movieFile": {"id": 70, "movieId": 7, "relativePath": "My.Secret.Home.Video.2011.1080p.BluRay.x264-JDOE.mkv",
                        "path": "/home/janedoe/movies/My Secret Home Video (2011)/My.Secret.Home.Video.2011.1080p.BluRay.x264-JDOE.mkv",
                        "sceneName": "My.Secret.Home.Video.2011.1080p.BluRay.x264-JDOE", "size": 1000,
                        "quality": {"quality": {"id": 7, "name": "Bluray-1080p"}}}}]
        """
        let status = #"{"appName": "Radarr", "version": "6.0.0", "instanceName": "Jane's Radarr", "startupPath": "/home/janedoe/radarr", "urlBase": ""}"#
        let maindata = """
        {"rid": 1, "full_update": true, "server_state": {"last_external_address_v4": "81.2.69.160", "dl_info_speed": 0},
         "categories": {"janes-stuff": {"name": "janes-stuff", "savePath": "/home/janedoe/dl"}}, "tags": [],
         "trackers": {"https://private-tracker.example.org/announce/\(key)": ["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]},
         "torrents": {"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa": {"name": "My.Secret.Home.Video.2011.1080p.BluRay.x264-JDOE",
            "save_path": "/home/janedoe/dl", "content_path": "/home/janedoe/dl/My.Secret.Home.Video.2011.1080p.BluRay.x264-JDOE.mkv",
            "tracker": "https://private-tracker.example.org/announce/\(key)", "category": "janes-stuff", "tags": "",
            "magnet_uri": "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=My.Secret.Home.Video", "added_on": 1764000000,
            "size": 1000, "progress": 1, "state": "uploading", "comment": "uploaded by janedoe"}}}
        """
        let me = """
        {"id": 1, "email": "jane.doe@mail.example", "displayName": "Jane Doe", "plexUsername": "janedoe", "username": null,
         "avatar": "https://plex.tv/users/abcdef0123456789/avatar", "permissions": 2, "userType": 1, "plexId": 1234567, "requestCount": 1}
        """
        let request = """
        {"pageInfo": {"pages": 1, "pageSize": 30, "results": 1, "page": 1}, "results": [{"id": 1, "status": 2, "type": "movie",
          "media": {"id": 1, "mediaType": "movie", "tmdbId": 424242, "tvdbId": null, "status": 5, "createdAt": "2025-11-20T10:00:00.000Z"},
          "requestedBy": {"id": 1, "email": "jane.doe@mail.example", "displayName": "Jane Doe", "plexUsername": "janedoe",
                          "avatar": "https://plex.tv/users/abcdef0123456789/avatar", "permissions": 2, "userType": 1},
          "createdAt": "2025-11-20T10:00:00.000Z"}]}
        """
        let indexers = """
        [{"id": 3, "name": "SuperSecretTracker", "definitionName": "supersecrettracker", "sortName": "supersecrettracker", "privacy": "private",
          "indexerUrls": ["https://supersecret.example.org/"], "fields": [{"name": "apiKey", "value": "\(key)"}, {"name": "baseUrl", "value": "https://supersecret.example.org/"}],
          "enable": true, "protocol": "torrent", "priority": 25}]
        """
        return [
            .radarr: [r("/api/v3/movie", "", movie), r("/api/v3/system/status", "", status)],
            .qbittorrent: [r("/api/v2/sync/maindata", "rid=0", maindata)],
            .seerr: [r("/api/v1/auth/me", "", me), r("/api/v1/request", "filter=all&skip=0&sort=added&take=30", request)],
            .prowlarr: [r("/api/v1/indexer", "", indexers)]
        ]
    }

    static func run() -> (Anonymizer, [FixtureKind: Anonymizer.Routes]) {
        let a = Anonymizer(options: .init(recordedAt: Date(timeIntervalSince1970: 1_764_000_000), secrets: [key, "janedoe"]))
        return (a, a.run(raw()))
    }

    static func text(_ out: [FixtureKind: Anonymizer.Routes]) -> String {
        out.values.flatMap { $0 }.map { String(decoding: $0.1, as: UTF8.self) }.joined(separator: "\n")
    }

    @Test func removesPersonalData() {
        let (a, out) = Self.run()
        let all = Self.text(out).lowercased()
        for needle in ["jane", "doe", "192.168.", "81.2.69.160", Self.key, "plex.tv/users", "@", "my secret home video",
                       "my.secret.home.video", "supersecret", "private-tracker", "jdoe", "1234567", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"] {
            #expect(!all.contains(needle.lowercased()), "\(needle) survived")
        }
        #expect(a.leaks(in: out).isEmpty)
        #expect(!a.denylistNames.isEmpty)
    }

    @Test func replacesMediaWithCatalogTitlesConsistently() throws {
        let (_, out) = Self.run()
        let movieData = try #require(out[.radarr]?.first { $0.0.path == "/api/v3/movie" }?.1)
        let movies = try JSONCoding.decoder.decode([RadarrMovie].self, from: movieData)
        let m = try #require(movies.first)
        let catalog = try #require(SyntheticCatalog.movies.first { $0.tmdbId == m.tmdbId })
        #expect(m.title == catalog.title)
        #expect(m.imdbId == catalog.imdbId)
        #expect(m.images?.first?.remoteUrl?.hasPrefix("https://image.tmdb.org/") == true)

        // Seerr refers to the same movie through the same new TMDB id.
        let reqData = try #require(out[.seerr]?.first { $0.0.path == "/api/v1/request" }?.1)
        let requests = try JSONCoding.decoder.decode(SeerrPagedRequests.self, from: reqData)
        #expect(requests.results.first?.media?.tmdbId == m.tmdbId)
        #expect(requests.results.first?.requestedBy?.displayName == "Alex")

        // The torrent is renamed after the synthetic title and keeps its quality tokens.
        let md = try #require(out[.qbittorrent]?.first?.1)
        let torrent = try #require(FixtureJSON.decode(md)?["torrents"]?.objectValue?.values.first)
        let name = try #require(torrent["name"]?.stringValue)
        #expect(name.hasPrefix(Scrubber.plain(catalog.title).replacingOccurrences(of: " ", with: ".")))
        #expect(name.contains("1080p") && name.contains("BluRay"))
        #expect(torrent["tracker"]?.stringValue?.hasSuffix(".example.invalid/announce") == true)
    }

    @Test func prowlarrIndexersAreRenamed() throws {
        let (_, out) = Self.run()
        let data = try #require(out[.prowlarr]?.first { $0.0.path == "/api/v1/indexer" }?.1)
        let ix = try JSONCoding.decoder.decode([ProwlarrIndexer].self, from: data)
        #expect(ix.first?.name == "Tracker A")
    }

    @Test func scrubberHandlesFreeText() {
        let s = Scrubber(seed: 1)
        s.add("Jane Doe", "Alex")
        let out = s.scrub("Jane Doe at http://192.168.1.20:8989/api?apikey=x from /home/janedoe/tv and jane@x.example")
        #expect(!out.contains("Jane") && !out.contains("192.168") && !out.contains("janedoe") && !out.contains("@"))
        #expect(out.hasPrefix("Alex"))
    }

    @Test func releaseNamesKeepQuality() {
        let n = ReleaseNames.make(title: "The Matrix", year: 1999, original: "Some.Private.Name.2010.2160p.UHD.BluRay.x265-GRP")
        #expect(n == "The.Matrix.1999.2160p.UHD.BluRay.x265-SYNTH")
    }
}

@Suite("Fixture engine")
struct FixtureEngineTests {
    @Test func queryNormalization() {
        #expect(QueryNormalizer.normalize("b=2&apikey=SECRET&a=1&X-Plex-Token=t") == "a=1&b=2")
        #expect(QueryNormalizer.normalize("a=1&b=2") == QueryNormalizer.normalize("b=2&a=1"))
    }

    @Test func globs() {
        #expect(Glob.match("/api/v1/movie/*", "/api/v1/movie/603"))
        #expect(Glob.match("/api/v3/series*", "/api/v3/series/1"))
        #expect(!Glob.match("/api/v1/tv/*", "/api/v1/movie/1"))
    }

    @Test func httpParser() {
        var buf = Data("GET /api/v3/movie?apikey=x&page=2 HTTP/1.1\r\nHost: a\r\nX-Api-Key: k\r\n\r\nGET".utf8)
        guard case .request(let req, let keepAlive) = HTTPParser.parse(&buf) else { Issue.record("not parsed"); return }
        #expect(req.method == "GET" && req.path == "/api/v3/movie" && req.value("page") == "2" && keepAlive)
        #expect(req.headers["x-api-key"] == "k")
        #expect(String(decoding: buf, as: UTF8.self) == "GET")
        guard case .incomplete = HTTPParser.parse(&buf) else { Issue.record("should wait for more"); return }
    }

    @Test func routeMatchingIgnoresAuthAndOrder() {
        let store = RouteStore(kind: .radarr, entries: [
            (Route(path: "/api/v3/queue", query: "includeMovie=true&page=1&pageSize=200", body: "q"), Data("[1]".utf8)),
            (Route(path: "/api/v3/movie", body: "m"), Data(#"[{"id": 5, "title": "x"}]"#.utf8))
        ])
        let engine = FixtureEngine(kind: .radarr, store: store)
        let exact = engine.respond(FixtureRequest(method: "GET", target: "/api/v3/queue?pageSize=200&apikey=zzz&includeMovie=true&page=1"))
        #expect(exact.status == 200 && exact.body == Data("[1]".utf8))
        let otherPage = engine.respond(FixtureRequest(method: "GET", target: "/api/v3/queue?page=3&pageSize=10&includeMovie=true"))
        #expect(otherPage.status == 200)
        let item = engine.respond(FixtureRequest(method: "GET", target: "/api/v3/movie/5"))
        #expect(FixtureJSON.decode(item.body)?["id"]?.intValue == 5)
        #expect(engine.respond(FixtureRequest(method: "GET", target: "/api/v3/nothing")).status == 404)
    }

    @Test func qbittorrentRidProtocol() {
        let store = RouteStore(kind: .qbittorrent, entries: [
            (Route(path: "/api/v2/sync/maindata", query: "rid=0", body: "m"), Data(#"{"rid": 9, "torrents": {"h": {"name": "n"}}}"#.utf8))
        ])
        let engine = FixtureEngine(kind: .qbittorrent, store: store)
        let full = FixtureJSON.decode(engine.respond(FixtureRequest(method: "GET", target: "/api/v2/sync/maindata?rid=0")).body)
        #expect(full?["rid"]?.intValue == 1 && full?["full_update"]?.boolValue == true && full?["torrents"]?["h"] != nil)
        let delta = FixtureJSON.decode(engine.respond(FixtureRequest(method: "GET", target: "/api/v2/sync/maindata?rid=1")).body)
        #expect(delta == ["rid": 2])
    }

    @Test func faultsAndLatency() {
        let engine = FixtureEngine(kind: .radarr, store: nil, faults: [FixtureFault.parse("/api/v3/movie*=401")!], delayMs: 25)
        let r = engine.respond(FixtureRequest(method: "GET", target: "/api/v3/movie"))
        #expect(r.status == 401 && r.delayMs == 25)
        #expect(FixtureFault.parse("timeout")?.mode == .timeout)
        #expect(FixtureFault.parse("x=malformed")?.path == "x")
        #expect(FixtureFault.parse("nonsense") == nil)
        let malformed = FixtureEngine.response(for: FixtureFault(mode: .malformed))
        #expect(FixtureJSON.decode(malformed.body) == nil)
    }

    @Test func dateShifterKeepsFormats() {
        let s = DateShifter(days: -2)
        #expect(s.shiftString("2026-03-01T10:00:00.000Z") == "2026-02-27T10:00:00.000Z")
        #expect(s.shiftString("2026-01-01") == "2025-12-30")
        #expect(s.shiftString("not a date") == "not a date")
        #expect(s.shift(["added_on": 1_764_000_000])["added_on"]?.doubleValue == Double(1_764_000_000 - 2 * 86_400))
    }

    @Test func helpers() {
        #expect(SHA256.hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let m = MultiMatcher(["secret", "tracker"])
        #expect(m.matches(in: "a secret here") == [0])
        #expect(m.matches(in: "nosecrets mytracker") == [])
    }

    @Test func hugeGeneratorIsDeterministic() throws {
        let a = HugeGenerator(kind: .radarr, seed: 1, movies: 300, series: 0, torrents: 0, template: nil, now: Date(timeIntervalSince1970: 1_767_225_600))
        let b = HugeGenerator(kind: .radarr, seed: 1, movies: 300, series: 0, torrents: 0, template: nil, now: Date(timeIntervalSince1970: 1_767_225_600))
        let ra = try #require(a.respond(FixtureRequest(method: "GET", path: "/api/v3/movie")))
        #expect(ra.body == b.respond(FixtureRequest(method: "GET", path: "/api/v3/movie"))?.body)
        let movies = try JSONCoding.decoder.decode([RadarrMovie].self, from: ra.body)
        #expect(movies.count == 300 && Set(movies.map(\.tmdbId)).count == 300)
    }

    @Test func emptyDatasetKeepsShapes() {
        let routes: [(Route, Data)] = [
            (Route(path: "/api/v3/movie", body: ""), Data(#"[{"id": 1}]"#.utf8)),
            (Route(path: "/api/v3/history", query: "page=1", body: ""), Data(#"{"page": 1, "totalRecords": 3, "records": [{"id": 1}]}"#.utf8)),
            (Route(path: "/api/v3/system/status", body: ""), Data(#"{"version": "6"}"#.utf8)),
            (Route(path: "/api/v3/movie/1", body: ""), Data(#"{"id": 1}"#.utf8))
        ]
        let out = EmptyDataset.make(from: routes, kind: .radarr)
        #expect(out.count == 3)
        #expect(FixtureJSON.decode(out[0].1) == [])
        #expect(FixtureJSON.decode(out[1].1)?["records"] == [] && FixtureJSON.decode(out[1].1)?["totalRecords"] == 0)
        #expect(FixtureJSON.decode(out[2].1)?["version"] == "6")
    }
}

@Suite("Fixture privacy")
struct FixturePrivacyTests {
    @Test func committedFixturesAreClean() {
        let findings = PrivacyScanner.scan(root: FixturePaths.root)
        #expect(findings.isEmpty, "\(findings.prefix(20).map(\.description).joined(separator: "\n"))")
    }

    @Test func denylistIsPresent() throws {
        let deny = try String(contentsOf: FixturePaths.root.appendingPathComponent(PrivacyScanner.denylistFile), encoding: .utf8)
        let lines = deny.split(whereSeparator: \.isNewline)
        #expect(lines.count > 100)
        #expect(lines.allSatisfy { $0.count == 64 })
    }

    @Test func everyDatasetHasAManifest() throws {
        for name in ["standard", "empty", "huge", "errors"] {
            let m = try FixtureManifest.load(from: FixturePaths.dataset(name))
            #expect(m.name == name)
            #expect(Set(m.services.map(\.kind)) == Set(FixtureKind.allCases))
        }
    }

    /// The scanner itself must catch every rule (guards against a silently broken privacy test).
    @Test func scannerCatchesPlantedData() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let planted = ["a.json": #"{"host": "192.168.1.4"}"#, "b.json": #"{"k": "0123456789abcdef0123456789abcdef"}"#,
                       "c.json": #"{"e": "someone@site"}"#, "d.json": #"{"n": "YOHANN"}"#, "e.json": #"{"n": "x passmail y"}"#,
                       "f.json": #"{"a": "https://plex.tv/users/1/avatar"}"#, "g.json": #"{"name": "Some.Private.Release-GRP"}"#]
        for (f, s) in planted { try Data(s.utf8).write(to: dir.appendingPathComponent(f)) }
        try Data((PrivacyScanner.denylistEntries("Some.Private.Release-GRP").joined(separator: "\n") + "\n").utf8)
            .write(to: dir.appendingPathComponent(PrivacyScanner.denylistFile))
        let hit = Set(PrivacyScanner.scan(root: dir).map(\.file))
        #expect(hit == Set(planted.keys))
    }
}

@Suite("Prowlarr decoding")
struct ProwlarrDecodingTests {
    @Test func indexerStatusWithoutId() throws {
        let data = Data(#"[{"indexerId": 4, "disabledTill": "2026-11-27T10:00:00Z", "mostRecentFailure": "2026-11-27T09:00:00Z"}]"#.utf8)
        let s = try JSONCoding.decoder.decode([ProwlarrIndexerStatus].self, from: data)
        #expect(s.first?.id == 4 && s.first?.indexerId == 4 && s.first?.disabledTill != nil)
    }
}
