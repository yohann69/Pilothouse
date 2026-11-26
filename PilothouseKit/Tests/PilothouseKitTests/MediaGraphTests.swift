import Foundation
import Testing
@testable import PilothouseKit

@Suite("MediaGraph")
struct MediaGraphTests {
    let plex = UUID(), radarr = UUID(), seerr = UUID(), qbt = UUID()

    @Test func parsesProviderGuids() {
        let ids = ExternalIDs.parse(guids: ["imdb://tt1375666", "tmdb://27205", "tvdb://123?lang=en", "com.plexapp.agents.imdb://tt0000001?lang=en"])
        #expect(ids.imdb == "tt1375666")
        #expect(ids.tmdb == 27205)
        #expect(ids.tvdb == 123)
        let jf = ExternalIDs.parse(providerIDs: ["Tmdb": "603", "Imdb": "tt0133093"])
        #expect(jf.tmdb == 603 && jf.imdb == "tt0133093")
    }

    @Test func joinsAcrossServices() async {
        let g = MediaGraph()
        let a = await g.register(type: .movie, title: "Inception", year: 2010, ids: .init(tmdb: 27205),
                                 ref: .init(service: radarr, kind: .radarr, id: "11", role: .managed))
        let b = await g.register(type: .movie, title: "Inception", ids: .init(tmdb: 27205, imdb: "tt1375666"),
                                 ref: .init(service: plex, kind: .plex, id: "rk42", role: .library))
        #expect(a == b)
        // imdb learnt from Plex lets a request keyed only by imdb join too
        let c = await g.register(type: .movie, title: "Inception", ids: .init(imdb: "TT1375666"),
                                 ref: .init(service: seerr, kind: .seerr, id: "9", role: .request))
        #expect(c == a)
        let e = await g.entity(a)
        #expect(e?.refs.count == 3)
        #expect(e?.ref(.plex)?.id == "rk42")
    }

    @Test func doesNotJoinDifferentTypes() async {
        let g = MediaGraph()
        let m = await g.register(type: .movie, title: "X", ids: .init(tmdb: 1), ref: .init(service: radarr, kind: .radarr, id: "1", role: .managed))
        let s = await g.register(type: .show, title: "X", ids: .init(tmdb: 1), ref: .init(service: plex, kind: .plex, id: "2", role: .library))
        #expect(m != s)
    }

    @Test func linksDownloadsAndRemoves() async {
        let g = MediaGraph()
        let ref = ServiceRef(service: radarr, kind: .radarr, id: "5", role: .managed)
        let id = await g.register(type: .movie, title: "Arco", ids: .init(tmdb: 5), ref: ref)
        let dl = ServiceRef(service: qbt, kind: .qbittorrent, id: "ABCDEF", role: .download)
        await g.linkDownload("ABCDEF", client: dl, to: id)
        #expect(await g.entity(downloadID: "abcdef")?.id == id)
        await g.remove(ref: ref)
        #expect(await g.entity(id)?.refs.count == 1)
        await g.remove(ref: dl)
        #expect(await g.entity(id) == nil)
        #expect(await g.count == 0)
    }
}
