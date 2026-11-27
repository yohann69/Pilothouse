import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A person (actor, director, writer…) as the request service (TMDB) describes them.
public struct SeerrPerson: Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var biography: String?
    public var birthday: String?
    public var deathday: String?
    public var placeOfBirth: String?
    public var knownFor: String?
    public var profilePath: String?
    public var alsoKnownAs: [String]

    init(_ j: JSONValue) {
        id = j["id"]?.intValue ?? 0
        name = j["name"]?.stringValue ?? ""
        biography = j["biography"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        birthday = j["birthday"]?.stringValue
        deathday = j["deathday"]?.stringValue
        placeOfBirth = j["placeOfBirth"]?.stringValue
        knownFor = j["knownForDepartment"]?.stringValue
        profilePath = j["profilePath"]?.stringValue
        alsoKnownAs = j["alsoKnownAs"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

/// One credit of a person: a movie or show they acted in or worked on.
public struct SeerrCredit: Sendable, Hashable, Identifiable {
    public var id: String           // credit id (unique per role)
    public var tmdbID: Int
    public var isMovie: Bool
    public var title: String
    public var role: String?        // character or job
    public var department: String?
    public var posterPath: String?
    public var backdropPath: String?
    public var date: String?
    public var voteAverage: Double?
    public var voteCount: Int?
    public var popularity: Double?
    public var genreIDs: [Int]
    public var overview: String?
    public var year: Int? { date.flatMap { $0.count >= 4 ? Int($0.prefix(4)) : nil } }

    /// For previews and tests.
    public static func preview(id: Int, title: String, date: String, poster: String?, rating: Double, role: String = "Actor") -> SeerrCredit {
        SeerrCredit(.object(["id": JSONValue(id), "title": .string(title), "releaseDate": .string(date), "posterPath": poster.map { .string($0) } ?? .null,
                             "voteAverage": .number(rating), "character": .string(role), "mediaType": "movie"]), crew: false)
    }

    init(_ j: JSONValue, crew: Bool) {
        tmdbID = j["id"]?.intValue ?? 0
        isMovie = (j["mediaType"]?.stringValue ?? (j["title"] != nil ? "movie" : "tv")) == "movie"
        id = j["creditId"]?.stringValue ?? "\(tmdbID)-\(crew)"
        title = j["title"]?.stringValue ?? j["name"]?.stringValue ?? ""
        role = crew ? j["job"]?.stringValue : j["character"]?.stringValue
        department = crew ? j["department"]?.stringValue : "Acting"
        posterPath = j["posterPath"]?.stringValue
        backdropPath = j["backdropPath"]?.stringValue
        date = j["releaseDate"]?.stringValue ?? j["firstAirDate"]?.stringValue
        voteAverage = j["voteAverage"]?.doubleValue
        voteCount = j["voteCount"]?.intValue
        popularity = j["popularity"]?.doubleValue
        genreIDs = j["genreIds"]?.arrayValue?.compactMap(\.intValue) ?? []
        overview = j["overview"]?.stringValue
    }
}

/// Crew member of a title (director, writer, composer…).
public struct SeerrCrew: Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var job: String
    public var department: String
    public var profilePath: String?
    public init(id: Int, name: String, job: String, department: String, profilePath: String?) {
        self.id = id; self.name = name; self.job = job; self.department = department; self.profilePath = profilePath
    }
}

/// Extra facts for a title's info panel.
public struct SeerrFacts: Sendable, Hashable {
    public var crew: [SeerrCrew] = []
    public var createdBy: [SeerrCrew] = []
    public var budget: Int?
    public var revenue: Int?
    public var originalLanguage: String?
    public var originalTitle: String?
    public var spokenLanguages: [String] = []
    public var countries: [String] = []
    public var companies: [String] = []
    public var networks: [String] = []
    public var status: String?
    public var releaseDate: String?
    public var lastAirDate: String?
    public var seasons: Int?
    public var episodes: Int?
    public var runtime: Int?
    public var voteAverage: Double?
    public var voteCount: Int?
    public var keywords: [String] = []
    public var homepage: String?
    public var imdbID: String?
    public var collection: (id: Int, name: String)?

    public static func == (a: Self, b: Self) -> Bool { a.crew == b.crew && a.budget == b.budget && a.status == b.status }
    public func hash(into h: inout Hasher) { h.combine(budget); h.combine(status) }

    public var directors: [SeerrCrew] { crew.filter { $0.job == "Director" } }
    public var writers: [SeerrCrew] { crew.filter { ["Screenplay", "Writer", "Story", "Novel", "Author"].contains($0.job) } }
    public var composers: [SeerrCrew] { crew.filter { $0.job == "Original Music Composer" || $0.job == "Music" } }
    public var photography: [SeerrCrew] { crew.filter { $0.job == "Director of Photography" } }
    public var producers: [SeerrCrew] { crew.filter { $0.job == "Producer" } }

    init(_ j: JSONValue) {
        func crewList(_ v: JSONValue?) -> [SeerrCrew] {
            (v?.arrayValue ?? []).compactMap { c in
                guard let id = c["id"]?.intValue, let name = c["name"]?.stringValue else { return nil }
                return SeerrCrew(id: id, name: name, job: c["job"]?.stringValue ?? "Creator", department: c["department"]?.stringValue ?? "",
                                 profilePath: c["profilePath"]?.stringValue)
            }
        }
        crew = crewList(j["credits"]?["crew"])
        createdBy = crewList(j["createdBy"])
        budget = j["budget"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
        revenue = j["revenue"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
        originalLanguage = j["originalLanguage"]?.stringValue
        originalTitle = j["originalTitle"]?.stringValue ?? j["originalName"]?.stringValue
        spokenLanguages = (j["spokenLanguages"]?.arrayValue ?? []).compactMap { $0["englishName"]?.stringValue ?? $0["name"]?.stringValue }
        countries = (j["productionCountries"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        companies = (j["productionCompanies"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        networks = (j["networks"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        status = j["status"]?.stringValue
        releaseDate = j["releaseDate"]?.stringValue ?? j["firstAirDate"]?.stringValue
        lastAirDate = j["lastAirDate"]?.stringValue
        seasons = j["numberOfSeasons"]?.intValue
        episodes = j["numberOfEpisodes"]?.intValue
        runtime = j["runtime"]?.intValue ?? j["episodeRunTime"]?.arrayValue?.first?.intValue
        voteAverage = j["voteAverage"]?.doubleValue
        voteCount = j["voteCount"]?.intValue
        keywords = (j["keywords"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        homepage = j["homepage"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        imdbID = j["externalIds"]?["imdbId"]?.stringValue ?? j["imdbId"]?.stringValue
        if let c = j["collection"], let id = c["id"]?.intValue { collection = (id, c["name"]?.stringValue ?? "") }
    }
}

/// Critic / audience scores reported by the request service (Rotten Tomatoes, IMDb).
public struct SeerrRatings: Sendable, Hashable {
    public var rtCritics: Int?
    public var rtAudience: Int?
    public var rtCriticsRating: String?     // "Certified Fresh", "Fresh", "Rotten"
    public var rtURL: String?
    public var imdb: Double?
    public var imdbURL: String?
}

public extension SeerrClient {
    func detailsRaw(tmdbId: Int, isMovie: Bool) async throws -> JSONValue {
        try await get(JSONValue.self, "\(isMovie ? "movie" : "tv")/\(tmdbId)")
    }

    func facts(tmdbId: Int, isMovie: Bool) async throws -> SeerrFacts { SeerrFacts(try await detailsRaw(tmdbId: tmdbId, isMovie: isMovie)) }

    func person(id: Int) async throws -> SeerrPerson { SeerrPerson(try await get(JSONValue.self, "person/\(id)")) }

    /// Everything a person appeared in or worked on, deduplicated per title (roles merged).
    func personCredits(id: Int) async throws -> [SeerrCredit] {
        let j = try await get(JSONValue.self, "person/\(id)/combined_credits")
        let cast = (j["cast"]?.arrayValue ?? []).map { SeerrCredit($0, crew: false) }
        let crew = (j["crew"]?.arrayValue ?? []).map { SeerrCredit($0, crew: true) }
        var seen: [String: SeerrCredit] = [:]
        for c in cast + crew where c.tmdbID > 0 {
            let key = "\(c.isMovie ? "m" : "t")\(c.tmdbID)"
            if var existing = seen[key] {
                if let r = c.role, !(existing.role ?? "").contains(r) { existing.role = [existing.role, r].compactMap { $0 }.joined(separator: " · ") }
                seen[key] = existing
            } else { seen[key] = c }
        }
        return Array(seen.values)
    }

    /// Rotten Tomatoes + IMDb scores (movies: ratingscombined; shows: Rotten Tomatoes only).
    func ratings(tmdbId: Int, isMovie: Bool) async throws -> SeerrRatings {
        var r = SeerrRatings()
        if isMovie {
            let j = try await get(JSONValue.self, "movie/\(tmdbId)/ratingscombined")
            r.rtCritics = j["rt"]?["criticsScore"]?.intValue
            r.rtAudience = j["rt"]?["audienceScore"]?.intValue
            r.rtCriticsRating = j["rt"]?["criticsRating"]?.stringValue
            r.rtURL = j["rt"]?["url"]?.stringValue
            r.imdb = j["imdb"]?["criticsScore"]?.doubleValue
            r.imdbURL = j["imdb"]?["url"]?.stringValue
        } else {
            let j = try await get(JSONValue.self, "tv/\(tmdbId)/ratings")
            r.rtCritics = j["criticsScore"]?.intValue
            r.rtAudience = j["audienceScore"]?.intValue
            r.rtCriticsRating = j["criticsRating"]?.stringValue
            r.rtURL = j["url"]?.stringValue
        }
        return r
    }

    /// TMDB genre id → name, for movies and shows.
    func genreNames(isMovie: Bool) async throws -> [Int: String] {
        let list = try await get([JSONValue].self, "genres/\(isMovie ? "movie" : "tv")")
        return Dictionary(list.compactMap { g in g["id"]?.intValue.map { ($0, g["name"]?.stringValue ?? "") } }, uniquingKeysWith: { a, _ in a })
    }
}
