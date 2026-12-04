import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Model

/// Someone who won or was nominated for an award for a title.
public struct AwardPerson: Sendable, Hashable, Codable {
    public var name: String
    public var tmdbID: Int?
    public var wikidataID: String
    public init(name: String, tmdbID: Int? = nil, wikidataID: String) { self.name = name; self.tmdbID = tmdbID; self.wikidataID = wikidataID }
}

/// One award won or one nomination, for the title itself or for one of its people.
public struct AwardEntry: Sendable, Hashable, Codable, Identifiable {
    public var awardID: String        // Wikidata item, e.g. Q102427
    public var labelEN: String
    public var labelFR: String?
    public var groupKey: String       // "oscars", "cannes", … or the group's own name
    public var groupEN: String
    public var groupFR: String?
    public var ceremony: String?      // "92nd Academy Awards"
    public var year: Int?
    public var won: Bool
    public var people: [AwardPerson]

    public var id: String { "\(awardID)|\(year ?? 0)|\(won)|\(people.map(\.wikidataID).joined(separator: ","))" }
    /// The award's name in the user's language ("Academy Award for Best Picture" / "Oscar du meilleur film").
    public var award: String { AwardEntry.french ? (labelFR ?? labelEN) : labelEN }
    /// The award family ("Academy Awards", "Cannes Film Festival").
    public var group: String { AwardEntry.french ? (groupFR ?? groupEN) : groupEN }
    /// The first person, for single-person awards.
    public var person: AwardPerson? { people.first }
    /// The category without the family ("Best Picture", "Meilleur film"); the full name when there is none.
    public var category: String { Self.category(of: award) }
    /// How prominent the family is (lower is more prominent).
    public var rank: Int { groupKey == "other" ? 1000 : AwardFamily.known[groupKey]?.rank ?? 100 }

    static var french: Bool { Locale.preferredLanguages.first?.hasPrefix("fr") ?? false }

    static func category(of label: String) -> String {
        let lower = label.lowercased()
        for marker in ["meilleure ", "meilleur ", "meilleurs ", "meilleures "] {
            if let r = lower.range(of: marker) {
                let tail = String(label[r.lowerBound...])
                return tail.prefix(1).uppercased() + tail.dropFirst()
            }
        }
        if let r = label.range(of: " for ") { return String(label[r.upperBound...]) }
        return label
    }
}

/// All the awards for one title.
public struct TitleAwards: Sendable, Hashable, Codable {
    public var wins: [AwardEntry]
    public var nominations: [AwardEntry]
    public init(wins: [AwardEntry] = [], nominations: [AwardEntry] = []) { self.wins = wins; self.nominations = nominations }

    public var isEmpty: Bool { wins.isEmpty && nominations.isEmpty }

    /// Distinct awards won in a family (four people sharing one Oscar count once).
    public func wins(in key: String) -> Int { Set(wins.filter { $0.groupKey == key }.map { "\($0.awardID)|\($0.year ?? 0)" }).count }
    public func nominations(in key: String) -> Int { Set(nominations.filter { $0.groupKey == key }.map { "\($0.awardID)|\($0.year ?? 0)" }).count }
    public var oscarWins: Int { wins(in: "oscars") }
    public var oscarNominations: Int { nominations(in: "oscars") }

    public struct Group: Sendable, Hashable, Identifiable {
        public var key: String
        public var name: String
        public var rank: Int
        public var wins: [AwardEntry]
        public var nominations: [AwardEntry]
        public var id: String { key }
    }

    /// By award family: the prestigious ones first, then the busiest.
    public var groups: [Group] {
        var byKey: [String: Group] = [:]
        for e in wins + nominations {
            var g = byKey[e.groupKey] ?? Group(key: e.groupKey, name: e.group, rank: e.rank, wins: [], nominations: [])
            if e.won { g.wins.append(e) } else { g.nominations.append(e) }
            byKey[e.groupKey] = g
        }
        return byKey.values.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if $0.wins.count != $1.wins.count { return $0.wins.count > $1.wins.count }
            if $0.nominations.count != $1.nominations.count { return $0.nominations.count > $1.nominations.count }
            return $0.name < $1.name
        }
    }

    /// The family with the most prominent wins (for a badge: "Palme d'Or", "Golden Globe winner").
    public var topWin: AwardEntry? {
        wins.min { ($0.rank, -($0.year ?? 0)) < ($1.rank, -($1.year ?? 0)) }
    }
}

/// Well-known award families, matched by name so that "92nd Academy Awards", "Academy Award for Best
/// Picture" and "Oscars du cinéma" land in the same group.
public struct AwardFamily: Sendable {
    public var key: String
    public var en: String
    public var fr: String
    public var rank: Int
    var keywords: [String]

    public static let all: [AwardFamily] = [
        // Order matters: "British Academy Film Award" must not be read as an Academy Award.
        AwardFamily(key: "bafta", en: "BAFTA Awards", fr: "BAFTA", rank: 4, keywords: ["bafta", "british academy"]),
        AwardFamily(key: "oscars", en: "Academy Awards", fr: "Oscars", rank: 1, keywords: ["academy award", "oscar"]),
        AwardFamily(key: "cannes", en: "Cannes Film Festival", fr: "Festival de Cannes", rank: 2, keywords: ["cannes", "palme d"]),
        AwardFamily(key: "globes", en: "Golden Globes", fr: "Golden Globes", rank: 3, keywords: ["golden globe"]),
        AwardFamily(key: "cesar", en: "César Awards", fr: "César", rank: 5, keywords: ["césar", "cesar award"]),
        AwardFamily(key: "emmys", en: "Emmy Awards", fr: "Emmy Awards", rank: 3, keywords: ["emmy"]),
        AwardFamily(key: "venice", en: "Venice Film Festival", fr: "Mostra de Venise", rank: 5, keywords: ["venice", "golden lion", "lion d'or", "mostra"]),
        AwardFamily(key: "berlin", en: "Berlin Film Festival", fr: "Berlinale", rank: 5, keywords: ["berlin", "golden bear", "ours d'or"]),
        AwardFamily(key: "sag", en: "Screen Actors Guild Awards", fr: "Screen Actors Guild Awards", rank: 6,
                    keywords: ["screen actors guild", "actor award for outstanding", "actor awards"]),
        AwardFamily(key: "critics", en: "Critics' Choice Awards", fr: "Critics' Choice Awards", rank: 7,
                    keywords: ["critics' choice", "critics choice", "broadcast film critics"]),
        AwardFamily(key: "spirit", en: "Independent Spirit Awards", fr: "Independent Spirit Awards", rank: 8, keywords: ["independent spirit"]),
        AwardFamily(key: "sundance", en: "Sundance Film Festival", fr: "Festival de Sundance", rank: 8, keywords: ["sundance"]),
        AwardFamily(key: "grammys", en: "Grammy Awards", fr: "Grammy Awards", rank: 8, keywords: ["grammy"]),
        AwardFamily(key: "annie", en: "Annie Awards", fr: "Annie Awards", rank: 9, keywords: ["annie award"]),
        AwardFamily(key: "saturn", en: "Saturn Awards", fr: "Saturn Awards", rank: 9, keywords: ["saturn award"]),
        AwardFamily(key: "mtv", en: "MTV Movie & TV Awards", fr: "MTV Movie & TV Awards", rank: 20, keywords: ["mtv movie"]),
        AwardFamily(key: "kca", en: "Kids' Choice Awards", fr: "Kids' Choice Awards", rank: 20, keywords: ["kids' choice"]),
        AwardFamily(key: "teen", en: "Teen Choice Awards", fr: "Teen Choice Awards", rank: 20, keywords: ["teen choice"]),
        AwardFamily(key: "pcas", en: "People's Choice Awards", fr: "People's Choice Awards", rank: 20, keywords: ["people's choice"]),
    ]
    static let known: [String: AwardFamily] = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })

    static func match(_ texts: [String?]) -> AwardFamily? {
        for t in texts.compactMap({ $0?.lowercased() }) {
            if let f = all.first(where: { f in f.keywords.contains { t.contains($0) } }) { return f }
        }
        return nil
    }
}

// MARK: - Service

/// Awards and nominations for a film or series, and those its cast and crew received for it, read from
/// Wikidata (free, keyless). Only public catalogue ids are sent. Results are cached for a week, on disk
/// (Caches/Pilothouse/Awards) and in memory.
public actor TitleAwardsService {
    public static let shared = TitleAwardsService()

    private var memory: [String: TitleAwards] = [:]
    private var inflight: [String: Task<TitleAwards, Never>] = [:]
    private var incomplete: [String: (Date, TitleAwards)] = [:]
    private let folder: URL?
    private let maxAge: TimeInterval = 7 * 86_400
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 35
        cfg.httpAdditionalHeaders = ["User-Agent": "Pilothouse (https://github.com/yohann69/Pilothouse)",
                                     "Accept": "application/sparql-results+json"]
        return URLSession(configuration: cfg)
    }()

    public init(cacheFolder: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Pilothouse/Awards", isDirectory: true)) {
        folder = cacheFolder
    }

    /// The awards, from memory only (no wait): lets a view show them on its first frame when known.
    public func cached(imdb: String?, tmdb: Int?, isMovie: Bool) -> TitleAwards? {
        Self.key(imdb: imdb, tmdb: tmdb, isMovie: isMovie).flatMap { memory[$0] }
    }

    public func awards(imdb: String?, tmdb: Int?, isMovie: Bool) async -> TitleAwards {
        guard let key = Self.key(imdb: imdb, tmdb: tmdb, isMovie: isMovie),
              let match = Self.match(imdb: imdb, tmdb: tmdb, isMovie: isMovie) else { return TitleAwards() }
        if let m = memory[key] { return m }
        if let disk = readDisk(key) { memory[key] = disk; return disk }
        if let (d, partial) = incomplete[key], Date().timeIntervalSince(d) < 600 { return partial }
        if let running = inflight[key] { return await running.value }
        let task = Task { await self.fetch(match: match, key: key) }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        return result
    }

    private func fetch(match: String, key: String) async -> TitleAwards {
        async let work = run(Self.workQuery(match))
        async let people = run(Self.peopleQuery(match))
        let (w, p) = await (work, people)
        let awards = Self.parse(work: w ?? Data(), people: p ?? Data())
        // Only complete answers are kept; after a timeout (the public endpoint is often busy) the partial
        // answer is reused for ten minutes, then the query runs again.
        if w != nil, p != nil {
            memory[key] = awards
            writeDisk(key, awards)
        } else {
            incomplete[key] = (.now, awards)
        }
        return awards
    }

    private func run(_ sparql: String) async -> Data? {
        var c = URLComponents(string: "https://query.wikidata.org/sparql")!
        c.queryItems = [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "query", value: sparql)]
        guard let url = c.url, let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    // MARK: Disk

    private struct Stored: Codable { var date: Date; var awards: TitleAwards }

    private func readDisk(_ key: String) -> TitleAwards? {
        guard let folder, let d = try? Data(contentsOf: folder.appendingPathComponent(key + ".json")),
              let s = try? JSONDecoder().decode(Stored.self, from: d), Date().timeIntervalSince(s.date) < maxAge else { return nil }
        return s.awards
    }

    private func writeDisk(_ key: String, _ a: TitleAwards) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(Stored(date: .now, awards: a)) {
            try? d.write(to: folder.appendingPathComponent(key + ".json"), options: .atomic)
        }
    }

    // MARK: Queries

    static func key(imdb: String?, tmdb: Int?, isMovie: Bool) -> String? {
        if let imdb = validIMDb(imdb) { return imdb }
        if let tmdb, tmdb > 0 { return "tmdb-\(isMovie ? "movie" : "tv")-\(tmdb)" }
        return nil
    }

    static func validIMDb(_ s: String?) -> String? {
        guard let s, s.hasPrefix("tt"), s.count > 2, s.dropFirst(2).allSatisfy(\.isNumber) else { return nil }
        return s
    }

    /// The triple that finds the work: IMDb id first, else the TMDB movie (P4947) or TV (P4983) id.
    static func match(imdb: String?, tmdb: Int?, isMovie: Bool) -> String? {
        if let imdb = validIMDb(imdb) { return "?work wdt:P345 \"\(imdb)\" ." }
        if let tmdb, tmdb > 0 { return "?work wdt:\(isMovie ? "P4947" : "P4983") \"\(tmdb)\" ." }
        return nil
    }

    private static let select = "SELECT DISTINCT ?status ?award ?awardEn ?awardFr ?groupEn ?groupFr ?time ?ceremonyEn ?person ?personLabel ?personTmdb WHERE {"

    /// Labels shared by both queries. The family is the award's "instance of" that is a "group of awards"
    /// (Q107655869): Academy Awards, Golden Globes, BAFTA… Plain label lookups (rather than the label
    /// service) keep the planner on the few rows that matter.
    private static let labels = """
      OPTIONAL { ?st pq:P585 ?time }
      OPTIONAL { ?st pq:P805 ?ceremony . ?ceremony rdfs:label ?ceremonyEn . FILTER(LANG(?ceremonyEn) = "en") }
      OPTIONAL { ?award rdfs:label ?awardEn . FILTER(LANG(?awardEn) = "en") }
      OPTIONAL { ?award rdfs:label ?awardFr . FILTER(LANG(?awardFr) = "fr") }
      OPTIONAL { ?award wdt:P31 ?group . ?group wdt:P31 wd:Q107655869 .
                 OPTIONAL { ?group rdfs:label ?groupEn . FILTER(LANG(?groupEn) = "en") }
                 OPTIONAL { ?group rdfs:label ?groupFr . FILTER(LANG(?groupFr) = "fr") } }
    }
    LIMIT 2000
    """

    /// Awards (P166) and nominations (P1411) on the work, with their winners (P1346) when stated.
    static func workQuery(_ match: String) -> String {
        """
        \(select)
          \(match)
          { ?work p:P166 ?st . ?st ps:P166 ?award . BIND("won" AS ?status) }
          UNION
          { ?work p:P1411 ?st . ?st ps:P1411 ?award . BIND("nominated" AS ?status) }
          OPTIONAL { ?st pq:P1346 ?person . OPTIONAL { ?person wdt:P4985 ?personTmdb } OPTIONAL { ?person rdfs:label ?personLabel . FILTER(LANG(?personLabel) = "en") } }
        \(labels)
        """
    }

    /// Awards and nominations whose "for work" (P1686) is this work, received by its cast (P161), director
    /// (P57), screenwriter (P58), composer (P86) or director of photography (P344).
    static func peopleQuery(_ match: String) -> String {
        """
        \(select)
          \(match)
          # Start from the work's own people (a short list), then their statements for this work.
          ?work wdt:P161|wdt:P57|wdt:P58|wdt:P86|wdt:P344 ?person .
          { ?person p:P166 ?st . ?st ps:P166 ?award . BIND("won" AS ?status) }
          UNION
          { ?person p:P1411 ?st . ?st ps:P1411 ?award . BIND("nominated" AS ?status) }
          ?st pq:P1686 ?work .
          OPTIONAL { ?person wdt:P4985 ?personTmdb }
          OPTIONAL { ?person rdfs:label ?personLabel . FILTER(LANG(?personLabel) = "en") }
        \(labels)
        """
    }

    // MARK: Parsing

    private struct SPARQLResponse: Decodable {
        struct Cell: Decodable { var value: String }
        struct Results: Decodable { var bindings: [[String: Cell]] }
        var results: Results
    }

    struct Row {
        var won: Bool
        var award: String
        var awardEN: String
        var awardFR: String?
        var groupEN: String?
        var groupFR: String?
        var year: Int?
        var ceremony: String?
        var person: AwardPerson?
    }

    static func rows(_ data: Data) -> [Row] {
        guard let r = try? JSONDecoder().decode(SPARQLResponse.self, from: data) else { return [] }
        return r.results.bindings.compactMap { b -> Row? in
            guard let awardURI = b["award"]?.value else { return nil }
            let award = qid(awardURI)
            // Labels can be missing, or a bare Q-id when a label service answers.
            func label(_ k: String) -> String? { b[k]?.value.nilIfQID }
            // "International Submission to the Academy Awards" is a country's pick, not a nomination.
            if let en = label("awardEn"), en.lowercased().contains("submission") { return nil }
            let ceremony = label("ceremonyEn")
            var person: AwardPerson?
            if let p = b["person"]?.value {
                person = AwardPerson(name: label("personLabel") ?? qid(p), tmdbID: b["personTmdb"].flatMap { Int($0.value) }, wikidataID: qid(p))
            }
            return Row(won: b["status"]?.value == "won", award: award, awardEN: label("awardEn") ?? label("awardFr") ?? award,
                       awardFR: label("awardFr"), groupEN: label("groupEn"), groupFR: label("groupFr"),
                       year: b["time"].flatMap { Int($0.value.prefix(4)) } ?? ceremony.flatMap(yearIn), ceremony: ceremony, person: person)
        }
    }

    static func parse(work: Data, people: Data) -> TitleAwards {
        func entry(_ r: Row, people: [AwardPerson]) -> AwardEntry {
            let family = AwardFamily.match([r.groupEN, r.awardEN, r.ceremony])
            // Unknown families: the group, else the ceremony ("12th Dorian Awards"), else the award's own
            // prefix ("Dorian Award for Film of the Year" → "Dorian Awards"), else "Other Awards".
            let prefix = r.awardEN.range(of: " for ").map { String(r.awardEN[..<$0.lowerBound]) }.map { $0.hasSuffix("Award") ? $0 + "s" : $0 }
            let fallback = r.groupEN ?? r.ceremony.map(stripOrdinal) ?? prefix
            return AwardEntry(awardID: r.award, labelEN: r.awardEN, labelFR: r.awardFR,
                              groupKey: family?.key ?? fallback?.lowercased() ?? "other", groupEN: family?.en ?? fallback ?? "Other Awards",
                              groupFR: family?.fr ?? r.groupFR ?? (fallback == nil ? "Autres prix" : nil),
                              ceremony: r.ceremony, year: r.year, won: r.won, people: people)
        }
        // One entry per award, year and outcome: the same Oscar stated on the film (with its winners) and on
        // each winner (for work: the film) becomes one entry naming everyone.
        var entries: [String: AwardEntry] = [:]
        var order: [String] = []
        for r in rows(work) + rows(people) {
            let k = "\(r.award)|\(r.year ?? 0)|\(r.won)"
            if var e = entries[k] {
                if let p = r.person, !e.people.contains(where: { $0.wikidataID == p.wikidataID }) { e.people.append(p) }
                if e.ceremony == nil { e.ceremony = r.ceremony }
                if e.labelFR == nil { e.labelFR = r.awardFR }
                entries[k] = e
            } else {
                entries[k] = entry(r, people: r.person.map { [$0] } ?? [])
                order.append(k)
            }
        }

        let all = order.compactMap { entries[$0] }
        let wins = all.filter(\.won)
        // A nomination that led to a win is the win.
        let nominations = all.filter { n in
            !n.won && !wins.contains { w in
                w.awardID == n.awardID && (w.year == nil || n.year == nil || abs(w.year! - n.year!) <= 1)
                    && (n.people.isEmpty || w.people.isEmpty || n.people.contains { p in w.people.contains { $0.wikidataID == p.wikidataID } })
            }
        }
        func prominent(_ a: AwardEntry, _ b: AwardEntry) -> Bool {
            if a.rank != b.rank { return a.rank < b.rank }
            if a.year != b.year { return (a.year ?? 0) > (b.year ?? 0) }
            return a.labelEN < b.labelEN
        }
        return TitleAwards(wins: wins.sorted(by: prominent), nominations: nominations.sorted(by: prominent))
    }

    static func qid(_ uri: String) -> String { uri.components(separatedBy: "/").last ?? uri }

    static func yearIn(_ s: String) -> Int? {
        guard let r = s.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) else { return nil }
        return Int(s[r])
    }

    /// "92nd Academy Awards" → "Academy Awards".
    static func stripOrdinal(_ s: String) -> String {
        s.replacingOccurrences(of: #"^\s*(\d+(st|nd|rd|th|e|re|er)?|(19|20)\d{2})\s+"#, with: "", options: .regularExpression)
    }
}

private extension String {
    /// nil for a bare Wikidata id ("Q4649838"), which the label service returns when a label is missing.
    var nilIfQID: String? {
        if isEmpty { return nil }
        if first == "Q", dropFirst().allSatisfy(\.isNumber) { return nil }
        return self
    }
}
