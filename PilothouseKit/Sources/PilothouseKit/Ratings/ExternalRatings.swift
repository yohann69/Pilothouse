import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One score from one source, normalized for display.
public struct RatingScore: Sendable, Hashable, Identifiable {
    public enum Source: String, Sendable, Hashable, CaseIterable {
        case tmdb = "TMDB", imdb = "IMDb", rottenCritics = "Rotten Tomatoes", rottenAudience = "Popcornmeter",
             metacritic = "Metacritic", letterboxd = "Letterboxd", allocinePress = "AlloCiné Presse", allocineAudience = "AlloCiné Spectateurs", trakt = "Trakt"
    }
    public var source: Source
    public var value: Double          // in the source's own scale
    public var scale: Double          // 10, 100 or 5
    public var votes: Int?
    public var url: URL?
    public var label: String?         // e.g. "Certified Fresh"
    public var id: String { source.rawValue }
    /// 0…1 for meters.
    public var fraction: Double { min(1, max(0, value / scale)) }
    public var display: String {
        switch scale {
        case 100: "\(Int(value.rounded()))%"
        case 5: String(format: "%.1f", value)
        default: String(format: "%.1f", value)
        }
    }
    public init(source: Source, value: Double, scale: Double, votes: Int? = nil, url: URL? = nil, label: String? = nil) {
        self.source = source; self.value = value; self.scale = scale; self.votes = votes; self.url = url; self.label = label
    }
}

/// Ratings that no connected service provides: Letterboxd and AlloCiné, read from their public pages
/// (JSON-LD `aggregateRating`). Pages are found through Wikidata, which maps IMDb ids to each site's id.
/// Only public catalogue ids are sent; results are cached for a day.
public actor ExternalRatings {
    public static let shared = ExternalRatings()
    private var cache: [String: (Date, [RatingScore])] = [:]
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.httpAdditionalHeaders = ["User-Agent": "Pilothouse/2.0 (macOS media app)", "Accept-Language": "en,fr;q=0.8"]
        return URLSession(configuration: cfg)
    }()

    public func scores(imdb: String?, tmdb: Int?, isMovie: Bool) async -> [RatingScore] {
        let key = "\(imdb ?? "")|\(tmdb ?? 0)|\(isMovie)"
        if let (d, v) = cache[key], Date().timeIntervalSince(d) < 86_400 { return v }
        var out: [RatingScore] = []
        let ids = await wikidataIDs(imdb: imdb, tmdb: tmdb, isMovie: isMovie)
        async let lb = letterboxd(slug: ids.letterboxd, tmdb: isMovie ? tmdb : nil)
        async let ac = allocine(id: ids.allocine, isMovie: isMovie)
        out += await lb
        out += await ac
        cache[key] = (.now, out)
        return out
    }

    // MARK: Wikidata

    struct SiteIDs { var letterboxd: String?; var allocine: String? }

    func wikidataIDs(imdb: String?, tmdb: Int?, isMovie: Bool) async -> SiteIDs {
        let match: String
        if let imdb, !imdb.isEmpty { match = "?item wdt:P345 \"\(imdb)\"." }
        else if let tmdb { match = "?item wdt:\(isMovie ? "P4947" : "P4983") \"\(tmdb)\"." }
        else { return SiteIDs() }
        // P6127 Letterboxd film id · P1265 AlloCiné film id · P1267 AlloCiné series id
        let sparql = "SELECT ?lb ?acf ?acs WHERE { \(match) OPTIONAL { ?item wdt:P6127 ?lb } OPTIONAL { ?item wdt:P1265 ?acf } OPTIONAL { ?item wdt:P1267 ?acs } } LIMIT 1"
        var c = URLComponents(string: "https://query.wikidata.org/sparql")!
        c.queryItems = [URLQueryItem(name: "query", value: sparql), URLQueryItem(name: "format", value: "json")]
        guard let url = c.url, let (data, _) = try? await session.data(from: url),
              let j = try? JSONDecoder().decode(JSONValue.self, from: data),
              let row = j["results"]?["bindings"]?.arrayValue?.first else { return SiteIDs() }
        return SiteIDs(letterboxd: row["lb"]?["value"]?.stringValue,
                       allocine: row[isMovie ? "acf" : "acs"]?["value"]?.stringValue ?? row["acf"]?["value"]?.stringValue)
    }

    // MARK: Letterboxd

    func letterboxd(slug: String?, tmdb: Int?) async -> [RatingScore] {
        let url: URL?
        if let slug { url = URL(string: "https://letterboxd.com/film/\(slug)/") }
        else if let tmdb { url = URL(string: "https://letterboxd.com/tmdb/\(tmdb)/") }   // redirects to the film page
        else { url = nil }
        guard let url, let (data, resp) = try? await session.data(from: url),
              let html = String(data: data, encoding: .utf8), let agg = Self.aggregate(in: html) else { return [] }
        return [RatingScore(source: .letterboxd, value: agg.value, scale: agg.best ?? 5, votes: agg.count, url: resp.url ?? url)]
    }

    // MARK: AlloCiné

    func allocine(id: String?, isMovie: Bool) async -> [RatingScore] {
        guard let id else { return [] }
        let page = isMovie ? "https://www.allocine.fr/film/fichefilm_gen_cfilm=\(id).html" : "https://www.allocine.fr/series/ficheserie_gen_cserie=\(id).html"
        guard let url = URL(string: page), let (data, _) = try? await session.data(from: url),
              let html = String(data: data, encoding: .utf8) else { return [] }
        var out: [RatingScore] = []
        // The page shows "Presse" and "Spectateurs" ratings as "x,y" out of 5 next to their labels.
        for (label, source) in [("Presse", RatingScore.Source.allocinePress), ("Spectateurs", .allocineAudience)] {
            if let v = Self.allocineScore(html, label: label) { out.append(RatingScore(source: source, value: v, scale: 5, url: url)) }
        }
        if out.isEmpty, let agg = Self.aggregate(in: html) {
            out.append(RatingScore(source: .allocineAudience, value: agg.value, scale: agg.best ?? 5, votes: agg.count, url: url))
        }
        return out
    }

    static func allocineScore(_ html: String, label: String) -> Double? {
        guard let r = html.range(of: ">\(label)") ?? html.range(of: "\(label) <") else { return nil }
        let tail = html[r.upperBound...].prefix(1500)
        guard let m = tail.range(of: "stareval-note\">", options: .literal) else { return nil }
        let num = tail[m.upperBound...].prefix(6).replacingOccurrences(of: ",", with: ".")
        return Double(num.filter { $0.isNumber || $0 == "." })
    }

    // MARK: JSON-LD

    struct Aggregate { var value: Double; var best: Double?; var count: Int? }

    static func aggregate(in html: String) -> Aggregate? {
        var search = html[...]
        while let start = search.range(of: "<script type=\"application/ld+json\">") {
            let rest = search[start.upperBound...]
            guard let end = rest.range(of: "</script>") else { break }
            var json = String(rest[..<end.lowerBound])
            // Letterboxd wraps its JSON-LD in a CDATA comment.
            json = json.replacingOccurrences(of: "/* <![CDATA[ */", with: "").replacingOccurrences(of: "/* ]]> */", with: "")
            if let data = json.data(using: .utf8), let j = try? JSONDecoder().decode(JSONValue.self, from: data),
               let agg = j["aggregateRating"], let v = number(agg["ratingValue"]) {
                return Aggregate(value: v, best: number(agg["bestRating"]), count: number(agg["ratingCount"]).map(Int.init))
            }
            search = rest[end.upperBound...]
        }
        return nil
    }

    private static func number(_ v: JSONValue?) -> Double? {
        if let d = v?.doubleValue { return d }
        return v?.stringValue.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
    }
}
