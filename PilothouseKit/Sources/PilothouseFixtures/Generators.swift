import Foundation
import PilothouseKit

/// Procedural datasets, built at serve time from a seed so nothing large is committed.
public enum Generators {
    /// Builds the generator named in a manifest entry. `template` is the service's recorded store (if any):
    /// generated items copy the shape of its first recorded item, so they decode exactly like real ones.
    public static func make(_ spec: GeneratorSpec, kind: FixtureKind, template: RouteStore?, shift: DateShifter = DateShifter(days: 0),
                            now: Date = Date()) -> (any FixtureGenerator)? {
        switch spec.name {
        case "huge":
            return HugeGenerator(kind: kind, seed: spec.seed ?? 360, movies: spec.movies ?? 10_000, series: spec.series ?? 500,
                                 torrents: spec.torrents ?? 1_000, template: template, now: now)
        default:
            return nil
        }
    }
}

/// The `huge` dataset: thousands of library items derived from the synthetic catalog.
///
/// Titles cycle through `SyntheticCatalog`; after the first pass they get a numeric suffix ("Inception 2")
/// and synthetic ids above 9,000,000 so every item stays unique. Ids, sizes and dates are deterministic
/// for a given seed.
public final class HugeGenerator: FixtureGenerator, @unchecked Sendable {
    public let kind: FixtureKind
    let movies: [JSONValue]
    let series: [JSONValue]
    let episodesBySeries: [Int: [JSONValue]]
    let maindata: JSONValue?
    let now: Date
    private let moviesData: Data
    private let seriesData: Data

    public init(kind: FixtureKind, seed: UInt64, movies movieCount: Int, series seriesCount: Int, torrents torrentCount: Int,
                template: RouteStore?, now: Date) {
        self.kind = kind
        self.now = now
        var rng = SeededRandom(seed: seed)
        func first(_ path: String) -> [String: JSONValue]? {
            template?.lookup(FixtureRequest(method: "GET", path: path)).flatMap { FixtureJSON.decode($0.body)?.arrayValue?.first?.objectValue }
        }
        if kind == .radarr {
            let t = first("/api/v3/movie")
            movies = (0..<movieCount).map { HugeGenerator.movie($0, template: t, rng: &rng, now: now) }
        } else { movies = [] }
        if kind == .sonarr {
            let t = first("/api/v3/series")
            var s: [JSONValue] = []
            var eps: [Int: [JSONValue]] = [:]
            var episodeId = 1
            for i in 0..<seriesCount {
                let (v, e) = HugeGenerator.series(i, template: t, rng: &rng, now: now, episodeId: &episodeId)
                s.append(v)
                eps[i + 1] = e
            }
            series = s
            episodesBySeries = eps
        } else { series = []; episodesBySeries = [:] }
        if kind == .qbittorrent {
            maindata = HugeGenerator.maindata(torrentCount, seed: seed, template: template, rng: &rng, now: now)
        } else { maindata = nil }
        moviesData = FixtureJSON.encode(.array(movies), pretty: false)
        seriesData = FixtureJSON.encode(.array(series), pretty: false)
    }

    // MARK: Responses

    public func respond(_ req: FixtureRequest) -> FixtureResponse? {
        guard req.method == "GET" else { return nil }
        switch kind {
        case .radarr: return radarr(req)
        case .sonarr: return sonarr(req)
        case .qbittorrent:
            if req.path == "/api/v2/sync/maindata", let maindata { return .json(maindata) }
            return nil
        default: return nil
        }
    }

    private func radarr(_ req: FixtureRequest) -> FixtureResponse? {
        let p = req.path
        if p == "/api/v3/movie" { return FixtureResponse(body: moviesData) }
        if let id = Self.trailingID(p, prefix: "/api/v3/movie/") {
            return movies.indices.contains(id - 1) ? .json(movies[id - 1]) : .json(["message": "NotFound"], status: 404)
        }
        if p == "/api/v3/wanted/missing" {
            return page(movies.filter { $0["hasFile"]?.boolValue == false && $0["monitored"]?.boolValue == true }, req)
        }
        if p == "/api/v3/wanted/cutoff" { return page([], req) }
        if p == "/api/v3/calendar" { return .json(.array(inRange(movies, req, keys: ["inCinemas", "digitalRelease", "physicalRelease"]))) }
        if p == "/api/v3/moviefile", let id = req.value("movieId").flatMap(Int.init), movies.indices.contains(id - 1) {
            let m = movies[id - 1]
            return .json(m["movieFile"].map { $0.isNull ? [] : [$0] } ?? [])
        }
        return nil
    }

    private func sonarr(_ req: FixtureRequest) -> FixtureResponse? {
        let p = req.path
        if p == "/api/v3/series" { return FixtureResponse(body: seriesData) }
        if let id = Self.trailingID(p, prefix: "/api/v3/series/") {
            return series.indices.contains(id - 1) ? .json(series[id - 1]) : .json(["message": "NotFound"], status: 404)
        }
        if p == "/api/v3/episode", let id = req.value("seriesId").flatMap(Int.init) {
            var eps = episodesBySeries[id] ?? []
            if let s = req.value("seasonNumber").flatMap(Int.init) { eps = eps.filter { $0["seasonNumber"]?.intValue == s } }
            return .json(.array(eps))
        }
        if p == "/api/v3/calendar" {
            let all = episodesBySeries.keys.sorted().prefix(200).flatMap { id in
                (episodesBySeries[id] ?? []).map { e -> JSONValue in var e = e; e["series"] = series[id - 1]; return e }
            }
            return .json(.array(inRange(all, req, keys: ["airDateUtc"])))
        }
        if p == "/api/v3/wanted/missing" {
            let missing = episodesBySeries.keys.sorted().prefix(100).flatMap { episodesBySeries[$0] ?? [] }
                .filter { $0["hasFile"]?.boolValue == false && ($0["airDateUtc"]?.stringValue.flatMap(JSONCoding.parseDate) ?? .distantFuture) < now }
            return page(missing, req)
        }
        if p == "/api/v3/wanted/cutoff" { return page([], req) }
        return nil
    }

    private func page(_ items: [JSONValue], _ req: FixtureRequest) -> FixtureResponse {
        let n = max(1, Int(req.value("page") ?? "1") ?? 1)
        let size = max(1, Int(req.value("pageSize") ?? "50") ?? 50)
        let slice = items.dropFirst((n - 1) * size).prefix(size)
        return .json(["page": .number(Double(n)), "pageSize": .number(Double(size)), "sortKey": "title", "sortDirection": "ascending",
                      "totalRecords": .number(Double(items.count)), "records": .array(Array(slice))])
    }

    private func inRange(_ items: [JSONValue], _ req: FixtureRequest, keys: [String]) -> [JSONValue] {
        let start = req.value("start").flatMap(JSONCoding.parseDate) ?? now.addingTimeInterval(-7 * 86_400)
        let end = req.value("end").flatMap(JSONCoding.parseDate) ?? now.addingTimeInterval(30 * 86_400)
        return items.filter { v in
            keys.contains { k in v[k]?.stringValue.flatMap(JSONCoding.parseDate).map { $0 >= start && $0 <= end } ?? false }
        }
    }

    static func trailingID(_ path: String, prefix: String) -> Int? {
        guard path.hasPrefix(prefix) else { return nil }
        return Int(path.dropFirst(prefix.count))
    }

    static func iso(_ d: Date) -> String { d.formatted(.iso8601) }

    // MARK: Builders

    static let qualities: [(name: String, source: String, resolution: Int, id: Int)] = [
        ("Bluray-2160p", "bluray", 2160, 19), ("Bluray-1080p", "bluray", 1080, 7), ("WEBDL-1080p", "webdl", 1080, 3),
        ("WEBRip-1080p", "webrip", 1080, 15), ("Bluray-720p", "bluray", 720, 6), ("WEBDL-2160p", "webdl", 2160, 18)
    ]

    static func quality(_ q: (name: String, source: String, resolution: Int, id: Int)) -> JSONValue {
        ["quality": ["id": .number(Double(q.id)), "name": .string(q.name), "source": .string(q.source), "resolution": .number(Double(q.resolution)), "modifier": "none"],
         "revision": ["version": 1, "real": 0, "isRepack": false]]
    }

    static func movie(_ i: Int, template: [String: JSONValue]?, rng: inout SeededRandom, now: Date) -> JSONValue {
        let cat = SyntheticCatalog.movies
        let c = cat[i % cat.count]
        let round = i / cat.count
        let title = round == 0 ? c.title : "\(c.title) \(round + 1)"
        let tmdb = round == 0 ? c.tmdbId : 9_000_000 + i
        let id = i + 1
        let year = round == 0 ? c.year : min(2027, c.year + round)
        let hasFile = rng.next() % 100 < 82
        let monitored = rng.next() % 100 < 90
        let q = qualities[Int(rng.next() % UInt64(qualities.count))]
        let size = hasFile ? Double(1_200_000_000 + Int(rng.next() % 60_000_000_000)) : 0
        let added = now.addingTimeInterval(-Double(rng.next() % (3 * 365 * 86_400)))
        // A few titles release around "now" so the calendar has content.
        let release = i % 97 == 0 ? now.addingTimeInterval(Double(Int(rng.next() % (40 * 86_400)) - 10 * 86_400))
            : DateShifter.parseAnchor(c.releaseDate + "T00:00:00Z") ?? now
        let folder = "/data/media/movies/\(ReleaseNames.folder(title)) (\(year))"
        var o = template ?? [:]
        for k in ["movieFile", "collection", "alternateTitles", "keywords"] { o[k] = nil }
        o["id"] = .number(Double(id))
        o["title"] = .string(title); o["originalTitle"] = .string(title)
        o["sortTitle"] = .string(ReleaseNames.sortTitle(title)); o["cleanTitle"] = .string(ReleaseNames.cleanTitle(title))
        o["titleSlug"] = .string("\(tmdb)"); o["tmdbId"] = .number(Double(tmdb)); o["imdbId"] = .string(round == 0 ? c.imdbId : "")
        o["year"] = .number(Double(year)); o["overview"] = .string(c.overview); o["studio"] = .string(c.studio)
        o["runtime"] = .number(Double(c.runtime)); o["genres"] = .array(c.genres.map { .string($0) })
        o["status"] = .string(release < now ? "released" : "announced")
        o["inCinemas"] = .string(iso(release)); o["digitalRelease"] = .string(iso(release.addingTimeInterval(60 * 86_400)))
        o["physicalRelease"] = .string(iso(release.addingTimeInterval(90 * 86_400)))
        o["isAvailable"] = .bool(release < now); o["monitored"] = .bool(monitored); o["hasFile"] = .bool(hasFile)
        o["sizeOnDisk"] = .number(size); o["path"] = .string(folder); o["folderName"] = .string(folder)
        o["rootFolderPath"] = "/data/media/movies"; o["qualityProfileId"] = 1; o["minimumAvailability"] = "released"
        o["added"] = .string(iso(added)); o["tags"] = []; o["website"] = ""; o["youTubeTrailerId"] = ""
        o["images"] = [["coverType": "poster", "url": .string("/MediaCover/\(id)/poster.jpg"), "remoteUrl": .string(c.posterURL)],
                       ["coverType": "fanart", "url": .string("/MediaCover/\(id)/fanart.jpg"), "remoteUrl": .string(c.backdropURL)]]
        o["ratings"] = ["imdb": ["votes": .number(Double(rng.next() % 2_000_000)), "value": .number(c.rating), "type": "user"],
                        "tmdb": ["votes": .number(Double(rng.next() % 30_000)), "value": .number(c.rating), "type": "user"]]
        o["popularity"] = .number(Double(rng.next() % 10_000) / 100)
        o["statistics"] = ["movieFileCount": .number(hasFile ? 1 : 0), "sizeOnDisk": .number(size), "releaseGroups": hasFile ? ["SYNTH"] : []]
        o["movieFileId"] = .number(hasFile ? Double(id) : 0)
        if hasFile {
            let rel = "\(ReleaseNames.folder(title)) (\(year)) \(q.name).mkv"
            o["movieFile"] = ["id": .number(Double(id)), "movieId": .number(Double(id)), "relativePath": .string(rel),
                              "path": .string(folder + "/" + rel), "size": .number(size), "dateAdded": .string(iso(added)),
                              "releaseGroup": "SYNTH", "quality": quality(q), "languages": [["id": 1, "name": "English"]],
                              "customFormats": [], "customFormatScore": 0, "qualityCutoffNotMet": false]
        }
        return .object(o)
    }

    static func series(_ i: Int, template: [String: JSONValue]?, rng: inout SeededRandom, now: Date,
                       episodeId: inout Int) -> (JSONValue, [JSONValue]) {
        let cat = SyntheticCatalog.series
        let c = cat[i % cat.count]
        let round = i / cat.count
        let title = round == 0 ? c.title : "\(c.title) \(round + 1)"
        let id = i + 1
        let tvdb = round == 0 ? c.tvdbId : 9_000_000 + i
        let tmdb = round == 0 ? c.tmdbId : 9_000_000 + i
        let seasonCount = max(1, min(c.seasons, 8))
        let perSeason = max(1, min(c.episodes / max(c.seasons, 1), 12))
        let continuing = !c.ended || i % 9 == 0
        let firstAired = DateShifter.parseAnchor(c.firstAirDate + "T00:00:00Z") ?? now
        var episodes: [JSONValue] = []
        var seasons: [JSONValue] = []
        var totalFiles = 0, totalEps = 0
        var totalSize = 0.0
        for s in 1...seasonCount {
            var files = 0
            var size = 0.0
            for e in 1...perSeason {
                // The last season of continuing shows airs weekly around "now".
                let air: Date = continuing && s == seasonCount
                    ? now.addingTimeInterval(Double((e - perSeason / 2) * 7 * 86_400 + (id % 7) * 86_400))
                    : firstAired.addingTimeInterval(Double((s - 1) * 365 + (e - 1) * 7) * 86_400)
                let has = air < now && rng.next() % 100 < 85
                let epSize = has ? Double(400_000_000 + Int(rng.next() % 4_000_000_000)) : 0
                if has { files += 1; size += epSize }
                episodes.append([
                    "id": .number(Double(episodeId)), "seriesId": .number(Double(id)), "tvdbId": 0,
                    "episodeFileId": .number(has ? Double(episodeId) : 0), "seasonNumber": .number(Double(s)),
                    "episodeNumber": .number(Double(e)), "title": .string("Episode \(e)"),
                    "airDate": .string(String(iso(air).prefix(10))), "airDateUtc": .string(iso(air)), "runtime": 45,
                    "overview": .string("Season \(s), episode \(e) of \(title). Synthetic fixture entry."),
                    "hasFile": .bool(has), "monitored": true, "unverifiedSceneNumbering": false
                ])
                episodeId += 1
            }
            totalFiles += files; totalEps += perSeason; totalSize += size
            seasons.append(["seasonNumber": .number(Double(s)), "monitored": true,
                            "statistics": ["episodeFileCount": .number(Double(files)), "episodeCount": .number(Double(perSeason)),
                                           "totalEpisodeCount": .number(Double(perSeason)), "sizeOnDisk": .number(size),
                                           "percentOfEpisodes": .number(Double(files) / Double(perSeason) * 100)]])
        }
        var o = template ?? [:]
        o["alternateTitles"] = nil
        let path = "/data/media/tv/\(ReleaseNames.folder(title))"
        o["id"] = .number(Double(id)); o["title"] = .string(title); o["sortTitle"] = .string(ReleaseNames.sortTitle(title))
        o["cleanTitle"] = .string(ReleaseNames.cleanTitle(title)); o["titleSlug"] = .string(ReleaseNames.slug(title) + (round == 0 ? "" : "-\(id)"))
        o["status"] = .string(continuing ? "continuing" : "ended"); o["ended"] = .bool(!continuing)
        o["overview"] = .string(c.overview); o["network"] = .string(c.network); o["airTime"] = "21:00"
        o["year"] = .number(Double(c.year)); o["path"] = .string(path); o["rootFolderPath"] = "/data/media/tv"
        o["qualityProfileId"] = 1; o["seasonFolder"] = true; o["monitored"] = true; o["monitorNewItems"] = "all"
        o["useSceneNumbering"] = false; o["runtime"] = 45; o["seriesType"] = "standard"
        o["tvdbId"] = .number(Double(tvdb)); o["tmdbId"] = .number(Double(tmdb)); o["imdbId"] = .string(round == 0 ? c.imdbId : "")
        o["tvRageId"] = 0; o["tvMazeId"] = 0; o["genres"] = .array(c.genres.map { .string($0) }); o["tags"] = []
        o["firstAired"] = .string(iso(firstAired)); o["added"] = .string(iso(now.addingTimeInterval(-Double(rng.next() % (2 * 365 * 86_400)))))
        o["images"] = [["coverType": "poster", "url": .string("/MediaCover/\(id)/poster.jpg"), "remoteUrl": .string(c.posterURL)],
                       ["coverType": "fanart", "url": .string("/MediaCover/\(id)/fanart.jpg"), "remoteUrl": .string(c.backdropURL)]]
        o["ratings"] = ["votes": .number(Double(rng.next() % 50_000)), "value": .number(c.rating)]
        o["seasons"] = .array(seasons)
        o["statistics"] = ["seasonCount": .number(Double(seasonCount)), "episodeFileCount": .number(Double(totalFiles)),
                           "episodeCount": .number(Double(totalEps)), "totalEpisodeCount": .number(Double(totalEps)),
                           "sizeOnDisk": .number(totalSize), "percentOfEpisodes": .number(Double(totalFiles) / Double(max(totalEps, 1)) * 100),
                           "releaseGroups": ["SYNTH"]]
        return (.object(o), episodes)
    }

    static func maindata(_ count: Int, seed: UInt64, template: RouteStore?, rng: inout SeededRandom, now: Date) -> JSONValue {
        let recorded = template?.lookup(FixtureRequest(method: "GET", path: "/api/v2/sync/maindata", query: [("rid", "0")]))
            .flatMap { FixtureJSON.decode($0.body) }
        let torrentTemplate = recorded?["torrents"]?.objectValue?.values.first?.objectValue ?? [:]
        let states = ["uploading", "stalledUP", "downloading", "pausedUP", "stoppedUP", "queuedDL", "stalledDL", "checkingUP"]
        let qualities = ["2160p.UHD.BluRay.x265.HDR", "1080p.BluRay.x264", "1080p.WEB-DL.DDP5.1.H.264", "720p.WEBRip.AAC"]
        var torrents: [String: JSONValue] = [:]
        var dl = 0.0, up = 0.0
        for i in 0..<count {
            let isMovie = i % 3 != 0
            let name: String
            if isMovie {
                let m = SyntheticCatalog.movies[i % SyntheticCatalog.movies.count]
                name = "\(Scrubber.plain(m.title).replacingOccurrences(of: " ", with: ".")).\(m.year).\(qualities[i % qualities.count])-\(ReleaseNames.groups[i % ReleaseNames.groups.count])"
            } else {
                let s = SyntheticCatalog.series[i % SyntheticCatalog.series.count]
                name = "\(Scrubber.plain(s.title).replacingOccurrences(of: " ", with: ".")).S\(String(format: "%02d", 1 + i % max(s.seasons, 1))).\(qualities[i % qualities.count])-\(ReleaseNames.groups[i % ReleaseNames.groups.count])"
            }
            let state = states[Int(rng.next() % UInt64(states.count))]
            let size = Double(500_000_000 + Int(rng.next() % 80_000_000_000))
            let downloading = state.hasSuffix("DL")
            let progress = downloading ? Double(rng.next() % 1000) / 1000 : 1
            let dls = state == "downloading" ? Double(rng.next() % 20_000_000) : 0
            let ups = state == "uploading" ? Double(rng.next() % 5_000_000) : 0
            dl += dls; up += ups
            let added = now.timeIntervalSince1970 - Double(rng.next() % (365 * 86_400))
            var t = torrentTemplate
            let hash = SeededRandom.hash40(seed, i)
            let save = isMovie ? "/data/torrents/movies" : "/data/torrents/tv"
            let values: [String: JSONValue] = [
                "name": .string(name), "hash": .string(hash), "infohash_v1": .string(hash), "infohash_v2": "",
                "state": .string(state), "size": .number(size), "total_size": .number(size), "progress": .number(progress),
                "downloaded": .number(size * progress), "completed": .number(size * progress), "amount_left": .number(size * (1 - progress)),
                "uploaded": .number(size * Double(rng.next() % 300) / 100), "ratio": .number(Double(rng.next() % 300) / 100),
                "dlspeed": .number(dls), "upspeed": .number(ups), "num_seeds": .number(Double(rng.next() % 50)),
                "num_leechs": .number(Double(rng.next() % 10)), "num_complete": .number(Double(rng.next() % 500)),
                "num_incomplete": .number(Double(rng.next() % 40)), "eta": .number(downloading ? Double(rng.next() % 86_400) : 8_640_000),
                "added_on": .number(added.rounded()), "completion_on": .number(downloading ? -1 : (added + 3_600).rounded()),
                "last_activity": .number((now.timeIntervalSince1970 - Double(rng.next() % 86_400)).rounded()),
                "category": .string(isMovie ? "radarr" : "sonarr"), "tags": "", "save_path": .string(save),
                "content_path": .string(save + "/" + name), "root_path": .string(save + "/" + name), "download_path": "",
                "tracker": .string("https://tracker-\(["a", "b", "c"][i % 3]).example.invalid/announce"),
                "magnet_uri": .string("magnet:?xt=urn:btih:\(hash)"), "priority": .number(downloading ? Double(i % 20 + 1) : 0),
                "seq_dl": false, "f_l_piece_prio": false, "force_start": false, "super_seeding": false, "auto_tmm": true,
                "dl_limit": -1, "up_limit": -1, "ratio_limit": -2, "seeding_time_limit": -2, "seeding_time": .number(Double(rng.next() % 2_000_000)),
                "time_active": .number(Double(rng.next() % 3_000_000)), "availability": .number(downloading ? 1.5 : -1),
                "comment": "", "private": false, "has_metadata": true
            ]
            for (k, v) in values { t[k] = v }
            torrents[hash] = .object(t)
        }
        var server = recorded?["server_state"]?.objectValue ?? [:]
        server["dl_info_speed"] = .number(dl); server["up_info_speed"] = .number(up)
        server["connection_status"] = "connected"
        return ["rid": 1, "full_update": true, "torrents": .object(torrents),
                "categories": ["radarr": ["name": "radarr", "savePath": "/data/torrents/movies"],
                               "sonarr": ["name": "sonarr", "savePath": "/data/torrents/tv"]],
                "tags": [], "trackers": [:], "server_state": .object(server)]
    }
}
