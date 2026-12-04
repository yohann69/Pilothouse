import SwiftUI
import PilothouseKit
import PilothouseUI

/// A title as the Library experience sees it: artwork, story, genres, a trailer — no file or quality jargon.
struct CinemaItem: Identifiable, Hashable {
    enum Kind: Hashable { case movie, show }
    enum Source: Hashable { case radarr(Int), sonarr(Int), media(MediaRoute), discover }

    var id: String
    var kind: Kind
    var title: String
    var year: Int?
    var overview: String?
    var tagline: String?
    var genres: [String] = []
    var runtime: Int?                 // minutes
    var rating: Double?               // 0–10
    var certification: String?
    var network: String?
    var posters: [URL?] = []
    var backdrops: [URL?] = []
    var logos: [URL?] = []
    var trailerKey: String?           // YouTube
    var tmdbID: Int?
    var tvdbID: Int?
    var imdbID: String?
    var added: Date?
    var available = true
    /// Scores the library already knows (Radarr: IMDb, TMDB, Metacritic, Rotten Tomatoes, Trakt).
    var knownRatings: [RatingScore] = []
    var episodesHave: Int?
    var episodesTotal: Int?
    var source: Source

    static func == (a: CinemaItem, b: CinemaItem) -> Bool { a.id == b.id && a.available == b.available && a.trailerKey == b.trailerKey }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// "2024 · Thriller · 2 h 05" — friendly, never technical.
    var metaLine: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let g = genres.first { parts.append(g) }
        if kind == .movie, let r = runtime, r > 0 { parts.append(r >= 60 ? "\(r / 60) h \(String(format: "%02d", r % 60))" : "\(r) min") }
        if kind == .show, let n = network { parts.append(n) }
        if let c = certification, !c.isEmpty { parts.append(c) }
        return parts.joined(separator: "  ·  ")
    }

    var ratingText: String? { rating.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil } }
}

@MainActor
enum CinemaCatalog {
    /// Building items (URLs, ratings…) for a whole library is costly and views ask often: cache per store,
    /// rebuilt only when the store's content signature changes.
    private static var movieCache: [ObjectIdentifier: (sig: Int, items: [CinemaItem])] = [:]
    private static var showCache: [ObjectIdentifier: (sig: Int, items: [CinemaItem])] = [:]

    static func movies(_ app: AppModel) -> [CinemaItem] {
        app.allRadarr.flatMap { store -> [CinemaItem] in
            var h = Hasher()
            h.combine(store.movies.count)
            for m in store.movies { h.combine(m.id); h.combine(m.downloaded); h.combine(m.youTubeTrailerId) }
            let sig = h.finalize()
            if let c = movieCache[ObjectIdentifier(store)], c.sig == sig { return c.items }
            let items = buildMovies(store)
            movieCache[ObjectIdentifier(store)] = (sig, items)
            return items
        }
    }

    static func shows(_ app: AppModel) -> [CinemaItem] {
        app.allSonarr.flatMap { store -> [CinemaItem] in
            var h = Hasher()
            h.combine(store.series.count)
            for s in store.series { h.combine(s.id); h.combine(s.statistics?.episodeFileCount) }
            let sig = h.finalize()
            if let c = showCache[ObjectIdentifier(store)], c.sig == sig { return c.items }
            let items = buildShows(store)
            showCache[ObjectIdentifier(store)] = (sig, items)
            return items
        }
    }

    private static func buildMovies(_ store: RadarrStore) -> [CinemaItem] {
        [store].flatMap { store in
            store.movies.compactMap { m -> CinemaItem? in
                guard let id = m.id else { return nil }
                let rating = m.ratings?.tmdb?.value ?? m.ratings?.imdb?.value
                var known: [RatingScore] = []
                if let r = m.ratings?.tmdb, let v = r.value, v > 0 { known.append(.init(source: .tmdb, value: v, scale: 10, votes: r.votes)) }
                if let r = m.ratings?.imdb, let v = r.value, v > 0 { known.append(.init(source: .imdb, value: v, scale: 10, votes: r.votes)) }
                if let r = m.ratings?.rottenTomatoes, let v = r.value, v > 0 { known.append(.init(source: .rottenCritics, value: v, scale: 100, votes: r.votes)) }
                if let r = m.ratings?.metacritic, let v = r.value, v > 0 { known.append(.init(source: .metacritic, value: v, scale: 100, votes: r.votes)) }
                if let r = m.ratings?.trakt, let v = r.value, v > 0 { known.append(.init(source: .trakt, value: v, scale: 10, votes: r.votes)) }
                var item = CinemaItem(id: "m\(store.config.id)\(id)", kind: .movie, title: m.title, year: m.year, overview: m.overview,
                                  genres: m.genres ?? [], runtime: m.runtime, rating: rating, certification: m.certification,
                                  network: m.studio, posters: store.posterURLs(m, width: 500), backdrops: store.fanartURLs(m, width: 1920),
                                  trailerKey: m.youTubeTrailerId.flatMap { $0.isEmpty ? nil : $0 }, tmdbID: m.tmdbId, imdbID: m.imdbId, added: m.added,
                                  available: m.downloaded, source: .radarr(id))
                item.knownRatings = known
                return item
            }
        }
    }

    private static func buildShows(_ store: SonarrStore) -> [CinemaItem] {
        [store].flatMap { store in
            store.series.compactMap { s -> CinemaItem? in
                guard let id = s.id else { return nil }
                let have = s.statistics?.episodeFileCount ?? 0
                return CinemaItem(id: "s\(store.config.id)\(id)", kind: .show, title: s.title, year: s.year, overview: s.overview,
                                  genres: s.genres ?? [], runtime: s.runtime, rating: s.ratings?.value, certification: s.certification,
                                  network: s.network, posters: store.posterURLs(s, width: 500), backdrops: store.fanartURLs(s, width: 1920),
                                  logos: store.logoURLs(s), tmdbID: (s.tmdbId ?? 0) > 0 ? s.tmdbId : nil, tvdbID: s.tvdbId, imdbID: s.imdbId, added: s.added,
                                  available: have > 0, episodesHave: have, episodesTotal: s.statistics?.episodeCount, source: .sonarr(id))
            }
        }
    }

    /// Everything you can watch, newest first.
    static func library(_ app: AppModel) -> [CinemaItem] {
        (movies(app) + shows(app)).filter(\.available).sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
    }

    /// Titles worth a full-screen spotlight: recent, with big artwork, trailers first.
    static func spotlight(_ app: AppModel) -> [CinemaItem] {
        let withArt = library(app).filter { $0.backdrops.contains { $0 != nil } }
        let recent = Array(withArt.prefix(24))
        let picked = recent.filter { $0.trailerKey != nil } + recent.filter { $0.trailerKey == nil }
        return Array(picked.prefix(7))
    }

    /// Genre shelves, most represented first.
    static func genreShelves(_ items: [CinemaItem], limit: Int = 5) -> [(String, [CinemaItem])] {
        var counts: [String: Int] = [:]
        for i in items { for g in i.genres.prefix(2) { counts[g, default: 0] += 1 } }
        return counts.filter { $0.value >= 4 }.sorted { $0.value > $1.value }.prefix(limit).map { g, _ in
            (g, items.filter { $0.genres.contains(g) }.shuffledStable(seed: g))
        }
    }

    static func acclaimed(_ items: [CinemaItem]) -> [CinemaItem] {
        items.filter { ($0.rating ?? 0) >= 7.4 }.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }
    }

    static func item(for discover: SeerrMediaResult, in app: AppModel) -> CinemaItem {
        let isMovie = discover.isMovie || discover.mediaType == nil && discover.title != nil
        let owned = (isMovie ? movies(app) : shows(app)).first { $0.tmdbID == discover.id }
        if let owned { return owned }
        return unowned(discover, isMovie: isMovie)
    }

    private static func unowned(_ discover: SeerrMediaResult, isMovie: Bool) -> CinemaItem {
        CinemaItem(id: "d\(isMovie ? "m" : "t")\(discover.id)", kind: isMovie ? .movie : .show, title: discover.displayTitle,
                          year: discover.year.flatMap(Int.init), overview: discover.overview, rating: discover.voteAverage,
                          posters: [TMDB.image(discover.posterPath, "w500")], backdrops: [TMDB.image(discover.backdropPath, "w1280")],
                          tmdbID: discover.id, available: false, source: .discover)
    }

    /// `item(for:in:)` for a whole page of results, looking the library up once instead of once per result.
    static func items(for results: [SeerrMediaResult], in app: AppModel) -> [CinemaItem] {
        var owned: [String: CinemaItem] = [:]
        for i in movies(app) { if let t = i.tmdbID { owned["m\(t)"] = i } }
        for i in shows(app) { if let t = i.tmdbID { owned["t\(t)"] = i } }
        return results.compactMap { r -> CinemaItem? in
            guard r.posterPath != nil, r.mediaType == "movie" || r.mediaType == "tv" || r.mediaType == nil else { return nil }
            let isMovie = r.isMovie || r.mediaType == nil && r.title != nil
            if let hit = owned["\(isMovie ? "m" : "t")\(r.id)"] { return hit }
            return unowned(r, isMovie: isMovie)
        }
    }

    /// Keys that identify a title across sources (TMDB id when known, then a normalised title), for deduplication.
    static func identityKeys(_ i: CinemaItem) -> [String] {
        let kind = i.kind == .movie ? "m" : "t"
        let title = "\(kind)|\(i.title.lowercased().filter { $0.isLetter || $0.isNumber })|\(i.year ?? 0)"
        if let t = i.tmdbID { return ["\(kind)\(t)", title] }
        return [i.id, title]
    }
}

enum TMDB {
    static func image(_ path: String?, _ size: String = "w780") -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }
}

/// Extra story for a title, from the request service (cast, tagline, trailers, "more like this").
@Observable @MainActor
final class CinemaDetails {
    var tagline: String?
    var cast: [SeerrCast] = []
    var trailerKey: String?
    var similar: [CinemaItem] = []
    /// The film series this title belongs to, in release order.
    var collection: (name: String, items: [CinemaItem])?
    var genres: [String] = []
    var facts: SeerrFacts?
    var ratings: [RatingScore] = []
    var loaded = false

    func load(_ item: CinemaItem, app: AppModel) async {
        guard let seerr = app.seerr, let tmdb = item.tmdbID else { loaded = true; return }
        let isMovie = item.kind == .movie
        async let d = try? seerr.client.details(tmdbId: tmdb, isMovie: isMovie)
        async let r = try? seerr.client.recommendations(tmdbId: tmdb, isMovie: isMovie)
        let (details, recs) = await (d, r)
        tagline = details?.tagline.flatMap { $0.isEmpty ? nil : $0 }
        cast = Array((details?.credits?.cast ?? []).prefix(16))
        trailerKey = item.trailerKey ?? details?.relatedVideos?.first(where: { $0.type == "Trailer" && $0.site == "YouTube" })?.key
        genres = details?.genres?.map(\.name) ?? []
        var related = recs?.results ?? []
        // Some titles have no recommendations: fall back to TMDB's "similar".
        if related.isEmpty { related = (try? await seerr.client.similarTitles(tmdbId: tmdb, isMovie: isMovie).results) ?? [] }
        let mapped = related.map { CinemaCatalog.item(for: $0, in: app) }
        // Titles you already have first: they're one click from playing.
        similar = mapped.filter(\.available) + mapped.filter { !$0.available }
        if isMovie, let c = try? await seerr.client.collection(ofMovie: tmdb) {
            collection = (c.name, c.parts.map { p in
                var p = p
                if p.mediaType == nil { p.mediaType = "movie" }
                return CinemaCatalog.item(for: p, in: app)
            })
        }
        loaded = true
        await loadFacts(item, seerr: seerr.client)
    }

    /// Info-panel facts and every score we can find, merged by source (library first, then the request service, then the web).
    func loadFacts(_ item: CinemaItem, seerr: SeerrClient) async {
        guard let tmdb = item.tmdbID else { return }
        let isMovie = item.kind == .movie
        async let f = try? seerr.facts(tmdbId: tmdb, isMovie: isMovie)
        async let r = try? seerr.ratings(tmdbId: tmdb, isMovie: isMovie)
        let (facts, sr) = await (f, r)
        self.facts = facts
        var scores = item.knownRatings
        func add(_ s: RatingScore) { if !scores.contains(where: { $0.source == s.source }) { scores.append(s) } }
        if let v = facts?.voteAverage, v > 0 { add(.init(source: .tmdb, value: v, scale: 10, votes: facts?.voteCount,
                                                         url: URL(string: "https://www.themoviedb.org/\(isMovie ? "movie" : "tv")/\(tmdb)"))) }
        if let v = sr?.imdb { add(.init(source: .imdb, value: v, scale: 10, url: sr?.imdbURL.flatMap(URL.init(string:)))) }
        if let v = sr?.rtCritics { add(.init(source: .rottenCritics, value: Double(v), scale: 100, url: sr?.rtURL.flatMap(URL.init(string:)), label: sr?.rtCriticsRating)) }
        if let v = sr?.rtAudience { add(.init(source: .rottenAudience, value: Double(v), scale: 100, url: sr?.rtURL.flatMap(URL.init(string:)))) }
        withAnimation(Cinema.reveal) { ratings = Self.ordered(scores) }
        let web = await ExternalRatings.shared.scores(imdb: facts?.imdbID ?? item.imdbID, tmdb: tmdb, isMovie: isMovie)
        for s in web { add(s) }
        withAnimation(Cinema.reveal) { ratings = Self.ordered(scores) }
    }

    /// One score out of 100 compiled from every source we found (weighted: critics, IMDb and Letterboxd count a bit more).
    var composite: (score: Int, sources: Int)? {
        let weights: [RatingScore.Source: Double] = [.rottenCritics: 1.1, .metacritic: 1.0, .imdb: 1.2, .letterboxd: 1.2, .tmdb: 0.8,
                                                     .allocinePress: 0.9, .allocineAudience: 0.6, .rottenAudience: 0.6, .trakt: 0.6]
        let used = ratings.filter { $0.value > 0 }
        guard !used.isEmpty else { return nil }
        let total = used.reduce(0.0) { $0 + (weights[$1.source] ?? 0.7) }
        let sum = used.reduce(0.0) { $0 + $1.fraction * (weights[$1.source] ?? 0.7) }
        return (Int((sum / total * 100).rounded()), used.count)
    }

    static func verdict(_ score: Int) -> String {
        switch score { case 85...: "Masterpiece"; case 75..<85: "Excellent"; case 65..<75: "Very good"; case 55..<65: "Good"; case 45..<55: "Mixed"; default: "Weak" }
    }

    static func ordered(_ s: [RatingScore]) -> [RatingScore] {
        let order = RatingScore.Source.allCases
        return s.sorted { (order.firstIndex(of: $0.source) ?? 99) < (order.firstIndex(of: $1.source) ?? 99) }
    }
}

/// Finds the playable copy of a title on a connected media server.
@MainActor
enum CinemaPlayback {
    static func match(_ item: CinemaItem, app: AppModel, index: MediaIndex? = nil) async -> (MSItem, UUID)? {
        if let hit = index?.entry(for: item) { return (hit.item, hit.server) }
        if case .media(let r) = item.source, let server = app.mediaServer(r.server),
           let it = try? await server.provider.item(r.itemID) { return (it, r.server) }
        for server in app.allMediaServers {
            guard let results = try? await server.provider.search(item.title, limit: 20) else { continue }
            let wanted: MSItem.Kind = item.kind == .movie ? .movie : .show
            if let hit = results.first(where: { $0.kind == wanted && ($0.year == nil || item.year == nil || abs(($0.year ?? 0) - (item.year ?? 0)) <= 1)
                                                && $0.title.localizedCaseInsensitiveCompare(item.title) == .orderedSame })
                ?? results.first(where: { $0.kind == wanted && $0.year == item.year }) {
                return (hit, server.config.id)
            }
        }
        return nil
    }
}

extension Array {
    /// Deterministic shuffle so shelves feel curated but don't jump around between refreshes.
    func shuffledStable(seed: String) -> [Element] {
        var gen = SeededGenerator(seed: UInt64(truncatingIfNeeded: seed.hashValueStable))
        return shuffled(using: &gen)
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private extension String {
    var hashValueStable: Int { unicodeScalars.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1.value) } }
}


/// Every movie and show on the connected media servers, keyed by external ids, so library titles know
/// instantly whether they're playable, watched or in progress.
@Observable @MainActor
final class MediaIndex {
    struct Entry { let item: MSItem; let server: UUID }
    private(set) var byTMDB: [Int: Entry] = [:]
    private(set) var byTVDB: [Int: Entry] = [:]
    private(set) var byIMDB: [String: Entry] = [:]
    private(set) var byTitle: [String: Entry] = [:]
    private(set) var loadedAt: Date?

    func entry(for item: CinemaItem) -> Entry? {
        let wanted: MSItem.Kind = item.kind == .movie ? .movie : .show
        let hit = item.tmdbID.flatMap { byTMDB[$0] } ?? item.tvdbID.flatMap { byTVDB[$0] } ?? item.imdbID.flatMap { byIMDB[$0] }
            ?? byTitle[Self.titleKey(item.title, item.year, wanted)]
        return hit?.item.kind == wanted ? hit : nil
    }

    /// 0…1 when partly watched (movie resume point, or episodes watched for a show).
    func progress(_ item: CinemaItem) -> Double? { entry(for: item)?.item.progress }

    func watched(_ item: CinemaItem) -> Bool {
        guard let i = entry(for: item)?.item else { return false }
        if i.kind == .show, let leaf = i.leafCount, leaf > 0 { return (i.viewedLeafCount ?? 0) >= leaf }
        return i.viewCount > 0 && (i.resumePosition ?? 0) == 0
    }

    func load(_ app: AppModel) async {
        if let t = loadedAt, Date().timeIntervalSince(t) < 60 { return }
        var tmdb: [Int: Entry] = [:], tvdb: [Int: Entry] = [:], imdb: [String: Entry] = [:], titles: [String: Entry] = [:]
        for server in app.allMediaServers {
            for lib in server.libraries where lib.type == .movies || lib.type == .shows {
                var query = MSQuery()
                query.limit = 500
                while true {
                    guard let page = try? await server.provider.items(in: lib.id, query: query) else { break }
                    for i in page.items where i.kind == .movie || i.kind == .show {
                        let e = Entry(item: i, server: server.config.id)
                        if let v = i.ids.tmdb { tmdb[v] = e }
                        if let v = i.ids.tvdb { tvdb[v] = e }
                        if let v = i.ids.imdb { imdb[v] = e }
                        titles[Self.titleKey(i.title, i.year, i.kind)] = e
                    }
                    query.offset += page.items.count
                    if page.items.isEmpty || query.offset >= page.total { break }
                }
            }
        }
        byTMDB = tmdb; byTVDB = tvdb; byIMDB = imdb; byTitle = titles
        loadedAt = .now
    }

    func invalidate() { loadedAt = nil }

    static func titleKey(_ t: String, _ y: Int?, _ k: MSItem.Kind) -> String {
        "\(k.rawValue)|\(t.lowercased().filter { $0.isLetter || $0.isNumber })|\(y ?? 0)"
    }
}
