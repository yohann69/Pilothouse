import Foundation
import Testing
@testable import PilothouseKit

private func object(_ v: JSONValue) throws -> [String: Any] {
    let data = try JSONEncoder().encode(v)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("Arr bulk editor")
struct ArrEditorTests {
    @Test func emptyChangesOnlySendIds() throws {
        let c = ArrEditorChanges()
        #expect(c.isEmpty)
        let o = try object(c.body(idsKey: "movieIds", ids: [1, 2]))
        #expect(o.keys.sorted() == ["movieIds"])
        #expect(o["movieIds"] as? [Int] == [1, 2])
    }

    @Test func radarrEditorBody() throws {
        let c = ArrEditorChanges(monitored: false, qualityProfileId: 4, rootFolderPath: "/movies2", moveFiles: true,
                                 tags: [3, 7], applyTags: .remove, minimumAvailability: "inCinemas")
        let o = try object(c.body(idsKey: "movieIds", ids: [10, 11, 12]))
        #expect(o["movieIds"] as? [Int] == [10, 11, 12])
        #expect(o["monitored"] as? Bool == false)
        #expect(o["qualityProfileId"] as? Int == 4)
        #expect(o["rootFolderPath"] as? String == "/movies2")
        #expect(o["moveFiles"] as? Bool == true)
        #expect(o["tags"] as? [Int] == [3, 7])
        #expect(o["applyTags"] as? String == "remove")
        #expect(o["minimumAvailability"] as? String == "inCinemas")
        #expect(o["seriesType"] == nil)
        #expect(o["seasonFolder"] == nil)
    }

    @Test func sonarrEditorBody() throws {
        let c = ArrEditorChanges(tags: [], applyTags: .replace, seriesType: "anime", seasonFolder: true)
        let o = try object(c.body(idsKey: "seriesIds", ids: [5]))
        #expect(o["seriesIds"] as? [Int] == [5])
        #expect(o["tags"] as? [Int] == [])
        #expect(o["applyTags"] as? String == "replace")
        #expect(o["seriesType"] as? String == "anime")
        #expect(o["seasonFolder"] as? Bool == true)
        #expect(o["monitored"] == nil)
        #expect(o["rootFolderPath"] == nil)
        #expect(o["moveFiles"] == nil)
    }

    @Test func deleteBodies() throws {
        let r = try object(RadarrClient.deleteEditorBody(ids: [1, 2], deleteFiles: true, addExclusion: false))
        #expect(r["movieIds"] as? [Int] == [1, 2])
        #expect(r["deleteFiles"] as? Bool == true)
        #expect(r["addImportExclusion"] as? Bool == false)
        let s = try object(SonarrClient.deleteEditorBody(ids: [9], deleteFiles: false, addExclusion: true))
        #expect(s["seriesIds"] as? [Int] == [9])
        #expect(s["deleteFiles"] as? Bool == false)
        #expect(s["addImportListExclusion"] as? Bool == true)
    }

    @Test func seasonPassBody() throws {
        let o = try object(SonarrClient.seasonPassBody(seriesIds: [1, 2], preset: .latestSeason))
        let series = try #require(o["series"] as? [[String: Any]])
        #expect(series.compactMap { $0["id"] as? Int } == [1, 2])
        #expect(series.allSatisfy { $0["monitored"] as? Bool == true })
        #expect((o["monitoringOptions"] as? [String: Any])?["monitor"] as? String == "latestSeason")
        let none = try object(SonarrClient.seasonPassBody(seriesIds: [3], preset: .none))
        #expect((none["series"] as? [[String: Any]])?.first?["monitored"] as? Bool == false)
    }

    @Test func renamePreviewDecoding() throws {
        let radarr = """
        [{"movieId": 7, "movieFileId": 70, "existingPath": "Old (2020)/old.mkv", "newPath": "New (2020)/New (2020) Bluray-1080p.mkv"}]
        """
        let r = try JSONCoding.decoder.decode([ArrRenameItem].self, from: Data(radarr.utf8))
        #expect(r.first?.fileId == 70)
        #expect(r.first?.movieId == 7)
        #expect(r.first?.newPath.hasPrefix("New (2020)") == true)

        let sonarr = """
        [{"seriesId": 3, "seasonNumber": 1, "episodeNumbers": [1, 2], "episodeFileId": 31,
          "existingPath": "Season 1/s01e01.mkv", "newPath": "Season 1/Show - S01E01-E02.mkv"}]
        """
        let s = try JSONCoding.decoder.decode([ArrRenameItem].self, from: Data(sonarr.utf8))
        #expect(s.first?.fileId == 31)
        #expect(s.first?.episodeNumbers == [1, 2])
        #expect(s.first?.seasonNumber == 1)
    }
}
