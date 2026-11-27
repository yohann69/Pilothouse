import Foundation
import Testing
@testable import PilothouseKit

/// Network-dependent: Wikidata, Letterboxd, AlloCiné (public pages). Enabled with PILOTHOUSE_NET_TESTS=1.
@Suite("External ratings (network)", .enabled(if: ProcessInfo.processInfo.environment["PILOTHOUSE_NET_TESTS"] == "1"))
struct ExternalRatingsLiveTests {
    @Test func inceptionHasLetterboxdAndAllocine() async {
        let s = await ExternalRatings.shared.scores(imdb: "tt1375666", tmdb: 27205, isMovie: true)
        print("scores:", s.map { "\($0.source.rawValue)=\($0.display)/\($0.scale)" })
        #expect(s.contains { $0.source == .letterboxd && $0.value > 3 })
        #expect(s.contains { $0.source == .allocinePress || $0.source == .allocineAudience })
    }
}

@Suite("Seerr people (live)", .enabled(if: Live.available))
struct SeerrPeopleLiveTests {
    @Test func factsPersonCreditsRatings() async throws {
        let s = SeerrClient(config: Live.configs[.seerr]!)
        let f = try await s.facts(tmdbId: 27205, isMovie: true)
        #expect(f.directors.contains { $0.name == "Christopher Nolan" })
        #expect((f.budget ?? 0) > 0)
        let nolan = try #require(f.directors.first)
        let p = try await s.person(id: nolan.id)
        #expect(p.biography?.isEmpty == false)
        let credits = try await s.personCredits(id: nolan.id)
        #expect(credits.contains { $0.title == "Interstellar" })
        let r = try await s.ratings(tmdbId: 27205, isMovie: true)
        print("rt:", r.rtCritics ?? -1, r.rtAudience ?? -1, "imdb:", r.imdb ?? -1)
        let tv = try await s.facts(tmdbId: 63247, isMovie: false)
        print("westworld creators:", tv.createdBy.map(\.name), "networks:", tv.networks)
    }
}
