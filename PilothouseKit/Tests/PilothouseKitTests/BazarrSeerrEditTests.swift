import Foundation
import Testing
@testable import PilothouseKit

/// Captures requests sent to `*.capture.test` and answers with a canned body per path.
final class CaptureStub: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable { var method: String; var url: URL; var body: Data }
    nonisolated(unsafe) static var seen: [Seen] = []
    nonisolated(unsafe) static var responses: [String: String] = [:]
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("capture.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
        }
        let url = request.url!
        Self.lock.lock()
        Self.seen.append(Seen(method: request.httpMethod ?? "GET", url: url, body: body))
        let text = Self.responses[url.path] ?? "{}"
        Self.lock.unlock()
        let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func reset(_ responses: [String: String] = [:]) {
        lock.lock(); seen = []; self.responses = responses; lock.unlock()
        HTTPClient.testProtocolClasses = [CaptureStub.self]
    }
    static func query(_ s: Seen) -> [String: String] {
        Dictionary((URLComponents(url: s.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                   uniquingKeysWith: { a, _ in a })
    }
}

@Suite("Bazarr + Seerr editing", .serialized)
struct BazarrSeerrEditTests {
    static func json(_ s: String) throws -> JSONValue { try JSONCoding.decoder.decode(JSONValue.self, from: Data(s.utf8)) }

    static let episode = """
    {"sonarrSeriesId": 4, "sonarrEpisodeId": 88, "seriesTitle": "Show", "title": "Pilot", "episode_number": "1x01",
     "subtitles": [{"code2": "en", "name": "English", "forced": false, "hi": true, "path": "/tv/Show/S01E01.en.hi.srt"}],
     "missing_subtitles": [{"code2": "fr", "name": "French", "forced": false, "hi": false}]}
    """

    // MARK: Bazarr

    @Test func uploadMultipart() throws {
        let item = BazarrItem(try Self.json(Self.episode), kind: .episode)
        let r = BazarrClient.uploadRequest(item, language: "fr", forced: true, hearingImpaired: false,
                                           filename: "Show.S01E01.fr.srt", data: Data("1\n00:00:01,000 --> 00:00:02,000\nSalut\n".utf8))
        #expect(r.path == "episodes/subtitles")
        guard case .multipart(let boundary, let data) = r.body else { Issue.record("not multipart"); return }
        let s = String(decoding: data, as: UTF8.self)
        for (k, v) in [("seriesid", "4"), ("episodeid", "88"), ("language", "fr"), ("forced", "True"), ("hi", "False")] {
            #expect(s.contains("name=\"\(k)\"\r\n\r\n\(v)\r\n"))
        }
        #expect(s.contains("name=\"file\"; filename=\"Show.S01E01.fr.srt\"\r\nContent-Type: application/x-subrip"))
        #expect(s.contains("Salut"))
        #expect(s.hasSuffix("--\(boundary)--\r\n"))

        let movie = BazarrItem(try Self.json(#"{"radarrId": 12, "title": "Film", "subtitles": [], "missing_subtitles": []}"#), kind: .movie)
        #expect(BazarrClient.uploadRequest(movie, language: "en", forced: false, hearingImpaired: true, filename: "a.ass", data: Data()).path == "movies/subtitles")
    }

    @Test func deleteAndSyncRequests() async throws {
        CaptureStub.reset()
        defer { HTTPClient.testProtocolClasses = [] }
        let item = BazarrItem(try Self.json(Self.episode), kind: .episode)
        let sub = try #require(item.subtitles.first)
        #expect(item.missing.map(\.code2) == ["fr"] && sub.hearingImpaired)
        let c = BazarrClient(config: ServiceConfig(kind: .bazarr, name: "Bazarr", url: "http://bazarr.capture.test", apiKey: "k"))
        try await c.delete(item, subtitle: sub)
        try await c.sync(item, subtitle: sub)
        try await c.resetProviders()
        let seen = CaptureStub.seen
        #expect(seen.count == 3)
        #expect(seen[0].method == "DELETE" && seen[0].url.path == "/api/episodes/subtitles")
        #expect(CaptureStub.query(seen[0]) == ["seriesid": "4", "episodeid": "88", "language": "en", "forced": "False", "hi": "True",
                                              "path": "/tv/Show/S01E01.en.hi.srt"])
        #expect(seen[1].method == "PATCH" && seen[1].url.path == "/api/subtitles")
        #expect(CaptureStub.query(seen[1])["action"] == "sync" && CaptureStub.query(seen[1])["type"] == "episode")
        #expect(seen[2].method == "POST" && seen[2].url.path == "/api/providers" && String(decoding: seen[2].body, as: UTF8.self) == "action=reset")
    }

    @Test func providersAndBlacklist() async throws {
        CaptureStub.reset([
            "/api/providers": #"{"data": [{"name": "opensubtitlescom", "status": "TooManyRequests", "retry": "in 2 hours"}]}"#,
            "/api/episodes/blacklist": #"{"data": [{"seriesTitle": "Show", "episode_number": "1x01", "episodeTitle": "Pilot", "sonarrSeriesId": 4, "sonarrEpisodeId": 88, "provider": "podnapisi", "subs_id": "abc", "language": {"name": "French", "code2": "fr"}, "timestamp": "3 days ago", "parsed_timestamp": "11/24/26 10:00:00"}]}"#,
            "/api/series": #"{"data": [{"sonarrSeriesId": 4, "title": "Show", "year": "2020", "episodeFileCount": 10, "episodeMissingCount": 3, "profileId": 1}], "total": 1}"#
        ])
        defer { HTTPClient.testProtocolClasses = [] }
        let c = BazarrClient(config: ServiceConfig(kind: .bazarr, name: "Bazarr", url: "http://bazarr.capture.test", apiKey: "k"))
        let p = try await c.providers()
        #expect(p.count == 1 && p[0].name == "opensubtitlescom" && p[0].isThrottled && p[0].retry == "in 2 hours")
        let b = try await c.blacklist(.episode)
        #expect(b.count == 1 && b[0].title == "Show" && b[0].subtitle == "1x01 · Pilot" && b[0].language == "French" && b[0].subsID == "abc")
        try await c.removeFromBlacklist(b[0])
        let last = try #require(CaptureStub.seen.last)
        #expect(last.method == "DELETE" && last.url.path == "/api/episodes/blacklist")
        #expect(CaptureStub.query(last) == ["provider": "podnapisi", "subs_id": "abc"])
        let s = try await c.series()
        #expect(s.first?.episodeMissingCount == 3 && s.first?.year == "2020")
    }

    // MARK: Seerr

    @Test func editRequestBody() async throws {
        CaptureStub.reset(["/api/v1/request/7": #"{"id": 7, "status": 1, "type": "tv", "is4k": true, "seasons": [{"seasonNumber": 1}, {"seasonNumber": 3}]}"#])
        defer { HTTPClient.testProtocolClasses = [] }
        let c = SeerrClient(config: ServiceConfig(kind: .seerr, name: "Seerr", url: "http://seerr.capture.test", apiKey: "k"))
        let r = try await c.updateRequest(id: 7, isMovie: false, seasons: [1, 3], is4k: true, serverId: 2, profileId: 6, rootFolder: "/tv4k")
        #expect(r.id == 7 && r.seasons?.map(\.seasonNumber) == [1, 3])
        let seen = try #require(CaptureStub.seen.last)
        #expect(seen.method == "PUT")
        let body = try JSONCoding.decoder.decode(JSONValue.self, from: seen.body)
        #expect(body["mediaType"]?.stringValue == "tv" && body["is4k"]?.boolValue == true)
        #expect(body["seasons"]?.arrayValue?.compactMap(\.intValue) == [1, 3])
        #expect(body["serverId"]?.intValue == 2 && body["profileId"]?.intValue == 6 && body["rootFolder"]?.stringValue == "/tv4k")

        let movie = SeerrClient.editBody(isMovie: true, seasons: [1], is4k: false, serverId: nil, profileId: nil, rootFolder: nil)
        #expect(movie["seasons"] == nil && movie["serverId"] == nil && movie["mediaType"]?.stringValue == "movie")
    }

    @Test func requestFiltersAndUsers() async throws {
        let plain = SeerrClient.requestsQuery(filter: .all, take: 30, skip: 0, sort: "added", mediaType: nil, requestedBy: nil)
        #expect(plain.map(\.0) == ["take", "skip", "filter", "sort"])   // unchanged, so recorded fixtures still match
        let q = Dictionary(uniqueKeysWithValues: SeerrClient.requestsQuery(filter: .pending, take: 30, skip: 0, sort: "added",
                                                                           mediaType: "tv", requestedBy: 3))
        #expect(q["mediaType"] == "tv" && q["requestedBy"] == "3" && q["filter"] == "pending")

        CaptureStub.reset(["/api/v1/user": #"{"pageInfo": {"pages": 1, "pageSize": 200, "results": 2, "page": 1}, "results": [{"id": 1, "displayName": "Alex", "permissions": 2}, {"id": 3, "plexUsername": "sam"}]}"#])
        defer { HTTPClient.testProtocolClasses = [] }
        let c = SeerrClient(config: ServiceConfig(kind: .seerr, name: "Seerr", url: "http://seerr.capture.test", apiKey: "k"))
        let users = try await c.users()
        #expect(users.map(\.name) == ["Alex", "sam"])
    }
}
