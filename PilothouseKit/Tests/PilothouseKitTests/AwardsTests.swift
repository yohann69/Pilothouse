import Foundation
import Testing
@testable import PilothouseKit

/// Wikidata SPARQL answers captured once (December 2026) with the exact queries `TitleAwardsService` sends.
private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Resources/awards"),
                           "missing fixture \(name).json")
    return try Data(contentsOf: url)
}

private func awards(_ imdb: String) throws -> TitleAwards {
    TitleAwardsService.parse(work: try fixture("work_\(imdb)"), people: try fixture("people_\(imdb)"))
}

@Suite("Title awards")
struct AwardsTests {
    @Test func parasite() throws {
        let a = try awards("tt6751668")
        #expect(a.oscarWins == 4)                                  // Picture, Director, Original Screenplay, International Feature
        #expect(a.wins(in: "cannes") == 1)
        #expect(a.groups.first?.key == "oscars")
        #expect(a.groups.map(\.key).contains("globes"))
        #expect(a.groups.map(\.key).contains("bafta"))
        // The won screenplay Oscar names both writers once, with their TMDB ids; its nomination is folded into the win.
        let screenplay = try #require(a.wins.first { $0.awardID == "Q41417" })
        #expect(Set(screenplay.people.map(\.name)) == ["Bong Joon-ho", "Han Jin-won"])
        #expect(screenplay.people.first { $0.name == "Bong Joon-ho" }?.tmdbID == 21684)
        #expect(screenplay.year == 2020)
        #expect(screenplay.ceremony == "92nd Academy Awards")
        #expect(!a.nominations.contains { $0.awardID == "Q41417" })
        #expect(!a.nominations.contains { $0.awardID == "Q102427" })   // Best Picture: won, not "nominated" too
        // Country submissions are not nominations.
        #expect(!a.nominations.contains { $0.labelEN.contains("Submission") })
        let palme = try #require(a.wins.first { $0.awardID == "Q179808" })
        #expect(palme.groupKey == "cannes" && palme.year == 2019 && palme.person?.name == "Bong Joon-ho")
        #expect(a.topWin?.groupKey == "oscars")
        #expect(a.nominations.count > 0)
    }

    @Test func catchingFire() throws {
        let a = try awards("tt1951264")
        #expect(a.oscarWins == 0)
        let lawrence = try #require(a.wins.first { $0.person?.name == "Jennifer Lawrence" })
        #expect(lawrence.person?.tmdbID == 72129)
        #expect(lawrence.groupKey == "mtv")
        #expect(lawrence.category == "Best Female Performance")
        #expect(a.wins.contains { $0.groupKey == "kca" && $0.people.isEmpty })    // Kids' Choice for Favorite Movie, to the film
        // Sutherland won the Teen Choice award he was nominated for: counted once, as a win.
        #expect(a.wins.contains { $0.groupKey == "teen" && $0.person?.name == "Donald Sutherland" })
        #expect(!a.nominations.contains { $0.groupKey == "teen" })
        #expect(a.nominations.contains { $0.groupKey == "mtv" && $0.person?.name == "Donald Sutherland" })
    }

    @Test func labelsAndQueries() {
        #expect(AwardEntry.category(of: "Academy Award for Best Picture") == "Best Picture")
        #expect(AwardEntry.category(of: "Oscar du meilleur film") == "Meilleur film")
        #expect(AwardEntry.category(of: "Palme d'Or") == "Palme d'Or")
        #expect(TitleAwardsService.stripOrdinal("92nd Academy Awards") == "Academy Awards")
        #expect(AwardFamily.match(["BAFTA Award for Best Film"])?.key == "bafta")
        #expect(AwardFamily.match(["British Academy Film Award for Best Director"])?.key == "bafta")
        #expect(AwardFamily.match(["Academy Award for Best Director"])?.key == "oscars")
        #expect(TitleAwardsService.match(imdb: "tt6751668", tmdb: 496243, isMovie: true) == "?work wdt:P345 \"tt6751668\" .")
        #expect(TitleAwardsService.match(imdb: nil, tmdb: 1396, isMovie: false) == "?work wdt:P4983 \"1396\" .")
        #expect(TitleAwardsService.match(imdb: "\" } DROP", tmdb: nil, isMovie: true) == nil)
        #expect(TitleAwardsService.workQuery("?work wdt:P345 \"tt1\" .").contains("pq:P1346"))
        #expect(TitleAwardsService.peopleQuery("?work wdt:P345 \"tt1\" .").contains("pq:P1686"))
    }

    @Test func diskCacheRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("awards-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try awards("tt6751668")
        let data = try JSONEncoder().encode(a)
        #expect(try JSONDecoder().decode(TitleAwards.self, from: data) == a)
        // No id, no query.
        #expect(await TitleAwardsService(cacheFolder: dir).awards(imdb: nil, tmdb: nil, isMovie: true).isEmpty)
    }

    /// Hits the public endpoint; run with PILOTHOUSE_LIVE=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PILOTHOUSE_LIVE"] == "1"))
    func live() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("awards-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = await TitleAwardsService(cacheFolder: dir).awards(imdb: "tt6751668", tmdb: nil, isMovie: true)
        #expect(a.oscarWins == 4)
    }
}
