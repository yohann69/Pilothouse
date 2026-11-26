#if canImport(Network)
import Foundation
import Testing
@testable import PilothouseFixtures
@testable import PilothouseKit

/// Starts a committed dataset on random loopback ports and hands out client configs for it.
final class FixtureStack: Sendable {
    let cluster: FixtureCluster

    private init(_ cluster: FixtureCluster) { self.cluster = cluster }

    static func start(_ name: String) async throws -> FixtureStack {
        let dataset = try FixtureDataset.load(FixturePaths.dataset(name))
        let cluster = FixtureCluster(dataset: dataset)
        try await cluster.start(randomPorts: true)
        return FixtureStack(cluster)
    }

    func config(_ kind: FixtureKind, timeout: Double = 10) -> ServiceConfig {
        let url = cluster.url(kind) ?? "http://127.0.0.1:1"
        precondition(url.hasPrefix("http://127.0.0.1:"), "fixtures must stay on localhost")
        return ServiceConfig(kind: kind.serviceKind, url: url, apiKey: "fixture-key", timeout: timeout)
    }

    var radarr: RadarrClient { RadarrClient(config: config(.radarr)) }
    var sonarr: SonarrClient { SonarrClient(config: config(.sonarr)) }
    var prowlarr: ProwlarrClient { ProwlarrClient(config: config(.prowlarr)) }
    var seerr: SeerrClient { SeerrClient(config: config(.seerr)) }
    var qbit: QBittorrentClient { QBittorrentClient(config: config(.qbittorrent)) }

    deinit { cluster.stop() }
}

private let catalogMovieIds = Set(SyntheticCatalog.movies.map(\.tmdbId))
private let catalogSeriesTvdb = Set(SyntheticCatalog.series.map(\.tvdbId))
private let window = (Date().addingTimeInterval(-60 * 86_400), Date().addingTimeInterval(120 * 86_400))

@Suite("Fixture contract: standard")
struct StandardFixtureContractTests {
    @Test func connectionTests() async throws {
        let s = try await FixtureStack.start("standard")
        for kind in FixtureKind.allCases {
            let info = try await ProviderRegistry.test(s.config(kind))
            #expect(!info.version.isEmpty, "\(kind)")
        }
    }

    @Test func radarr() async throws {
        let s = try await FixtureStack.start("standard")
        let r = s.radarr
        let movies = try await r.movies()
        #expect(movies.count >= 10)
        #expect(movies.allSatisfy { catalogMovieIds.contains($0.tmdbId) }, "every movie comes from the synthetic catalog")
        #expect(Set(movies.map(\.tmdbId)).count == movies.count)
        let withFile = try #require(movies.first { $0.hasFile == true && $0.id != nil })
        let one = try await r.movie(id: withFile.id!)
        #expect(one.tmdbId == withFile.tmdbId)
        _ = try await r.movieFiles(movieId: withFile.id!)
        _ = try await r.history(movieId: withFile.id!)
        _ = try await r.history()
        _ = try await r.queue()
        _ = try await r.calendar(start: window.0, end: window.1)
        _ = try await r.wantedMissing()
        _ = try await r.wantedCutoff()
        _ = try await r.lookup(term: "matrix")
        _ = try await r.releases(movieId: withFile.id!)
        #expect(try await r.qualityProfiles().isEmpty == false)
        #expect(try await r.rootFolders().isEmpty == false)
        _ = try await r.tags()
        _ = try await r.health()
        _ = try await r.diskSpace()
        _ = try await r.tasks()
        _ = try await r.commands()
        _ = try await r.queueStatus()
        _ = try await r.logs()
        _ = try await r.blocklist()
    }

    @Test func sonarr() async throws {
        let s = try await FixtureStack.start("standard")
        let c = s.sonarr
        let series = try await c.series()
        #expect(series.count >= 5)
        #expect(series.allSatisfy { catalogSeriesTvdb.contains($0.tvdbId ?? -1) })
        let first = try #require(series.first { $0.id != nil })
        _ = try await c.series(id: first.id!)
        let eps = try await c.episodes(seriesId: first.id!)
        #expect(eps.allSatisfy { $0.seriesId == first.id })
        _ = try await c.episodeFiles(seriesId: first.id!)
        _ = try await c.history(seriesId: first.id!)
        _ = try await c.history()
        _ = try await c.queue()
        _ = try await c.calendar(start: window.0, end: window.1)
        _ = try await c.wantedMissing()
        _ = try await c.wantedCutoff()
        _ = try await c.lookup(term: "the")
        _ = try await c.qualityProfiles()
        _ = try await c.rootFolders()
    }

    @Test func prowlarr() async throws {
        let s = try await FixtureStack.start("standard")
        let p = s.prowlarr
        let indexers = try await p.indexers()
        #expect(!indexers.isEmpty)
        #expect(indexers.allSatisfy { $0.name?.hasPrefix("Tracker ") == true })
        _ = try await p.indexerStats()
        _ = try await p.indexerStatuses()
        _ = try await p.applications()
        _ = try await p.downloadClients()
        _ = try await p.history()
        let results = try await p.search(query: "matrix")
        #expect(!results.isEmpty)
    }

    @Test func seerr() async throws {
        let s = try await FixtureStack.start("standard")
        let c = s.seerr
        _ = try await c.status()
        let me = try await c.me()
        #expect(me.email?.contains("@") != true)
        for cat in SeerrDiscoverCategory.allCases {
            let page = try await c.discover(cat)
            #expect(!page.results.isEmpty, "\(cat)")
        }
        _ = try await c.search("anything")
        let requests = try await c.requests()
        #expect(!requests.results.isEmpty)
        _ = try await c.requestCount()
        let detail = try await c.movie(tmdbId: 603)
        #expect(detail.displayTitle == "The Matrix")
        _ = try await c.recommendations(tmdbId: 603, isMovie: true)
        _ = try await c.tv(tmdbId: SyntheticCatalog.series[0].tmdbId)
        let servers = try await c.radarrServers()
        if let id = servers.first?.id { _ = try await c.serviceDetails(isMovie: true, serverId: id) }
        _ = try await c.sonarrServers()
        _ = try await c.issues()
    }

    @Test func qbittorrent() async throws {
        let s = try await FixtureStack.start("standard")
        let q = s.qbit
        try await q.login()
        let v = try await q.version()
        #expect(!v.isEmpty)
        let snap = try await q.sync()
        #expect(snap.fullUpdate && snap.torrents.count >= 5)
        let raw = SyntheticCatalog.movies.map(\.title) + SyntheticCatalog.series.map(\.title)
        let titles = raw + raw.map { Scrubber.plain($0).replacingOccurrences(of: " ", with: ".") }
        #expect(snap.torrents.allSatisfy { t in titles.contains { t.name.hasPrefix($0) } }, "torrent names come from catalog titles")
        // Second sync: an empty delta keeps the state.
        let delta = try await q.sync()
        #expect(!delta.fullUpdate && delta.torrents.count == snap.torrents.count)
        let t = try #require(snap.torrents.first)
        _ = try await q.properties(t.hash)
        _ = try await q.files(t.hash)
        _ = try await q.trackers(t.hash)
        _ = try await q.peers(t.hash)
        _ = try await q.webSeeds(t.hash)
        _ = try await q.preferences()
        _ = try await q.log()
        _ = try await q.altSpeedEnabled()
        #expect(!(try await q.defaultSavePath()).isEmpty)
    }

    @Test func idsAreConsistentAcrossServices() async throws {
        let s = try await FixtureStack.start("standard")
        let movies = Set(try await s.radarr.movies().map(\.tmdbId))
        let requests = try await s.seerr.requests(take: 100)
        let requested = requests.results.compactMap { $0.media }.filter { $0.mediaType == "movie" }.compactMap(\.tmdbId)
        #expect(requested.allSatisfy { catalogMovieIds.contains($0) })
        // Requested movies that Seerr reports as available must be in the Radarr library under the same id.
        let available = requests.results.compactMap(\.media).filter { $0.mediaType == "movie" && $0.status?.rawValue == 5 }.compactMap(\.tmdbId)
        #expect(available.allSatisfy { movies.contains($0) } || available.isEmpty)
    }
}

@Suite("Fixture contract: empty")
struct EmptyFixtureContractTests {
    @Test func everythingDecodesEmpty() async throws {
        let s = try await FixtureStack.start("empty")
        for kind in FixtureKind.allCases { _ = try await ProviderRegistry.test(s.config(kind)) }
        #expect(try await s.radarr.movies().isEmpty)
        #expect(try await s.radarr.queue().records.isEmpty)
        #expect(try await s.radarr.history().records.isEmpty)
        #expect(try await s.radarr.calendar(start: window.0, end: window.1).isEmpty)
        #expect(try await s.sonarr.series().isEmpty)
        #expect(try await s.sonarr.wantedMissing().records.isEmpty)
        #expect(try await s.prowlarr.indexers().isEmpty)
        #expect(try await s.seerr.requests().results.isEmpty)
        #expect(try await s.seerr.discover(.trending).results.isEmpty)
        let snap = try await s.qbit.sync()
        #expect(snap.torrents.isEmpty)
        #expect(try await s.radarr.rootFolders().isEmpty == false, "configuration survives")
    }
}

@Suite("Fixture contract: errors")
struct ErrorFixtureContractTests {
    @Test func radarrUnauthorized() async throws {
        let s = try await FixtureStack.start("errors")
        await #expect(throws: APIError.unauthorized("Radarr")) { try await s.radarr.movies() }
        await #expect(throws: APIError.unauthorized("Radarr")) { try await ProviderRegistry.test(s.config(.radarr)) }
    }

    @Test func sonarrServerErrorAndMalformed() async throws {
        let s = try await FixtureStack.start("errors")
        do { _ = try await s.sonarr.series(); Issue.record("expected 500") } catch let APIError.http(status, _) { #expect(status == 500) }
        do { _ = try await s.sonarr.calendar(start: window.0, end: window.1); Issue.record("expected decoding error") }
        catch APIError.decoding { }
        _ = try await s.sonarr.systemStatus() // unaffected endpoints still work
    }

    @Test func prowlarrMalformed() async throws {
        let s = try await FixtureStack.start("errors")
        do { _ = try await s.prowlarr.indexers(); Issue.record("expected decoding error") } catch APIError.decoding { }
    }

    @Test func seerrTimeoutAndNotFound() async throws {
        let s = try await FixtureStack.start("errors")
        let slow = SeerrClient(config: s.config(.seerr, timeout: 1))
        do { _ = try await slow.status(); Issue.record("expected timeout") } catch APIError.network { }
        do { _ = try await s.seerr.movie(tmdbId: 603); Issue.record("expected 404") } catch let APIError.http(status, _) { #expect(status == 404) }
        _ = try await s.seerr.me()
    }

    @Test func qbittorrentSyncFails() async throws {
        let s = try await FixtureStack.start("errors")
        do { _ = try await s.qbit.sync(); Issue.record("expected 500") } catch let APIError.http(status, _) { #expect(status == 500) }
        #expect(!(try await s.qbit.version()).isEmpty)
    }
}

@Suite("Fixture contract: huge")
struct HugeFixtureContractTests {
    @Test func largeLibrariesDecode() async throws {
        let s = try await FixtureStack.start("huge")
        let movies = try await s.radarr.movies()
        #expect(movies.count == 10_000)
        #expect(Set(movies.compactMap(\.id)).count == 10_000)
        let series = try await s.sonarr.series()
        #expect(series.count == 500)
        let eps = try await s.sonarr.episodes(seriesId: 1)
        #expect(!eps.isEmpty)
        let snap = try await s.qbit.sync()
        #expect(snap.torrents.count == 1_000)
    }
}
#endif
