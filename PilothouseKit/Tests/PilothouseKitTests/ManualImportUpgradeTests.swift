import Foundation
import Testing
@testable import PilothouseKit

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONCoding.decoder.decode(T.self, from: Data(json.utf8))
}

@Suite("Manual import")
struct ManualImportTests {
    @Test func decodesRadarrCandidates() throws {
        let json = """
        [{"path":"/downloads/Movie.2024.2160p.WEB.H265-GRP/Movie.2024.2160p.WEB.H265-GRP.mkv",
          "relativePath":"Movie.2024.2160p.WEB.H265-GRP.mkv","folderName":"Movie.2024.2160p.WEB.H265-GRP",
          "name":"Movie.2024.2160p.WEB.H265-GRP","size":20140234405,"releaseGroup":"GRP",
          "quality":{"quality":{"id":18,"name":"WEBDL-2160p","source":"webdl","resolution":2160,"modifier":"none"},
                     "revision":{"version":1,"real":0,"isRepack":false}},
          "languages":[{"id":2,"name":"French"},{"id":1,"name":"English"}],"qualityWeight":23,
          "movie":{"title":"Movie","tmdbId":42,"id":7,"year":2024},
          "downloadId":"ABC123","customFormats":[{"id":1,"name":"MULTI"}],"customFormatScore":0,"indexerFlags":0,
          "rejections":[{"reason":"Not an upgrade for existing movie file(s)","type":"permanent"}],"id":603268422}]
        """
        let items = try decode([ArrManualImportItem].self, json)
        #expect(items.count == 1)
        let i = try #require(items.first)
        #expect(i.itemId == 603268422)
        #expect(i.fileName == "Movie.2024.2160p.WEB.H265-GRP.mkv")
        #expect(i.movie?.id == 7)
        #expect(i.quality?.quality?.resolution == 2160)
        #expect(i.languages?.map(\.name) == ["French", "English"])
        #expect(i.isRejected)
        #expect(i.rejections?.first?.text == "Not an upgrade for existing movie file(s)")
        #expect(i.rejections?.first?.isPermanent == true)
    }

    @Test func decodesSonarrCandidatesWithMissingMatches() throws {
        let json = """
        [{"path":"/tv/Show/Show.S01E03.mkv","relativePath":"Show.S01E03.mkv","name":"Show.S01E03","size":10265967950,
          "qualityWeight":0,"customFormats":[],"customFormatScore":0,"indexerFlags":0,"releaseType":"unknown","rejections":[],"id":285944364},
         {"path":"/tv/Show/Show.S01E04.mkv","size":1,"seasonNumber":1,
          "series":{"id":10,"title":"Show","tvdbId":1},
          "episodes":[{"id":577,"seriesId":10,"seasonNumber":1,"episodeNumber":4,"monitored":true}],
          "rejections":[{"message":"Unable to parse file","type":"temporary"}],"id":1}]
        """
        let items = try decode([ArrManualImportItem].self, json)
        #expect(items[0].series == nil && items[0].episodes == nil && !items[0].isRejected)
        #expect(items[1].series?.id == 10)
        #expect(items[1].episodes?.map(\.code) == ["S01E04"])
        #expect(items[1].rejections?.first?.text == "Unable to parse file")
        #expect(items[1].rejections?.first?.isPermanent == false)
    }

    @Test func encodesCommandBody() throws {
        let quality = ArrQuality(quality: ArrQualityInfo(id: 7, name: "Bluray-1080p", source: "bluray", resolution: 1080))
        let files = [
            ArrManualImportFile(path: "/dl/a.mkv", folderName: "a", movieId: 7, quality: quality,
                                languages: [ArrLanguage(id: 1, name: "English")], releaseGroup: "GRP", downloadId: "ABC"),
            ArrManualImportFile(path: "/dl/b.mkv", seriesId: 10, seasonNumber: 1, episodeIds: [577, 578], quality: quality, languages: [])
        ]
        let body = try ArrManualImport.commandBody(files: files, mode: .copy)
        #expect(body["name"]?.stringValue == "ManualImport")
        #expect(body["importMode"]?.stringValue == "copy")
        let f = try #require(body["files"]?.arrayValue)
        #expect(f.count == 2)
        #expect(f[0]["path"]?.stringValue == "/dl/a.mkv")
        #expect(f[0]["movieId"]?.intValue == 7)
        #expect(f[0]["downloadId"]?.stringValue == "ABC")
        #expect(f[0]["quality"]?["quality"]?["id"]?.intValue == 7)
        #expect(f[0]["quality"]?["revision"]?["version"]?.intValue == 1)
        #expect(f[0]["languages"]?[0]?["id"]?.intValue == 1)
        #expect(f[0]["seriesId"] == nil)
        #expect(f[1]["episodeIds"]?.arrayValue?.compactMap(\.intValue) == [577, 578])
        #expect(f[1]["movieId"] == nil)
        // Round-trips through JSON text.
        let text = String(decoding: try JSONCoding.encoder.encode(body), as: UTF8.self)
        #expect(text.contains("\"ManualImport\""))
    }
}

@Suite("Upgrade radar")
struct UpgradeRadarTests {
    static let profileJSON = """
    {"id":4,"name":"HD-1080p","upgradeAllowed":true,"cutoff":1001,"cutoffFormatScore":0,"items":[
      {"quality":{"id":1,"name":"SDTV","source":"tv","resolution":480},"items":[],"allowed":true},
      {"quality":{"id":4,"name":"HDTV-720p","source":"tv","resolution":720},"items":[],"allowed":true},
      {"quality":{"id":5,"name":"WEBDL-720p","source":"webdl","resolution":720},"items":[],"allowed":false},
      {"quality":{"id":9,"name":"HDTV-1080p","source":"tv","resolution":1080},"items":[],"allowed":true},
      {"name":"Bluray/WEB 1080p","id":1001,"allowed":true,"items":[
        {"quality":{"id":3,"name":"WEBDL-1080p","source":"webdl","resolution":1080},"items":[],"allowed":true},
        {"quality":{"id":7,"name":"Bluray-1080p","source":"bluray","resolution":1080},"items":[],"allowed":true}]},
      {"quality":{"id":19,"name":"Bluray-2160p","source":"bluray","resolution":2160},"items":[],"allowed":false}]}
    """

    @Test func profileLadder() throws {
        let p = try decode(ArrQualityProfile.self, Self.profileJSON)
        #expect(p.tiers.count == 6)
        #expect(p.cutoffTier?.name == "Bluray/WEB 1080p")
        #expect(p.cutoffTier?.representative?.name == "Bluray-1080p")
        #expect(p.rank(ofQuality: 7) == 4)
        #expect(p.tierGap(fromQuality: 1) == 3)   // 720p, 1080p HDTV, group (WEBDL-720p not allowed)
        #expect(p.tierGap(fromQuality: 9) == 1)
        #expect(p.tierGap(fromQuality: 3) == 0)   // already in the cutoff group
        #expect(p.tierGap(fromQuality: 19) == 0)
        #expect(p.tierGap(fromQuality: 999) == 4) // unknown quality counts from the bottom
    }

    @Test func decodesCutoffPages() throws {
        let radarr = """
        {"page":1,"pageSize":1,"sortKey":"movieMetadata.sortTitle","sortDirection":"descending","totalRecords":37,
         "records":[{"title":"Movie","tmdbId":1,"id":43,"qualityProfileId":4,"hasFile":true,"sizeOnDisk":20140234405,
           "statistics":{"movieFileCount":1,"sizeOnDisk":20140234405,"releaseGroups":["BYOR"],
             "movieFileQualities":[{"id":18,"name":"WEBDL-2160p","source":"webdl","resolution":2160,"modifier":"none"}]}}]}
        """
        let page = try decode(ArrPage<RadarrMovie>.self, radarr)
        #expect(page.totalRecords == 37)
        #expect(page.records.first?.statistics?.movieFileQualities?.first?.id == 18)

        let sonarr = """
        {"page":1,"pageSize":1,"totalRecords":71,"records":[{"seriesId":10,"episodeFileId":227,"seasonNumber":1,"episodeNumber":4,
          "title":"Ep","airDateUtc":"2026-11-24T05:00:00Z","hasFile":true,"monitored":true,"id":577,
          "series":{"id":10,"title":"Show","qualityProfileId":4},
          "episodeFile":{"id":227,"seriesId":10,"seasonNumber":1,"size":9344606862,
            "quality":{"quality":{"id":18,"name":"WEBDL-2160p","source":"web","resolution":2160},"revision":{"version":1,"real":0,"isRepack":false}},
            "qualityCutoffNotMet":true}}]}
        """
        let sp = try decode(ArrPage<SonarrEpisode>.self, sonarr)
        let e = try #require(sp.records.first)
        #expect(e.episodeFile?.quality?.quality?.id == 18)
        #expect(e.episodeFile?.size == 9344606862)
        #expect(e.series?.qualityProfileId == 4)
    }

    @Test func gainHints() {
        let web720 = ArrQualityInfo(id: 5, name: "WEBDL-720p", source: "webdl", resolution: 720)
        let br1080 = ArrQualityInfo(id: 7, name: "Bluray-1080p", source: "bluray", resolution: 1080)
        let remux4k = ArrQualityInfo(id: 31, name: "Remux-2160p", source: "bluray", resolution: 2160, modifier: "remux")
        #expect(ArrQualityGain.hints(from: web720, to: br1080) == ["720p → 1080p", "WEB-DL → Blu-ray", "Higher bitrate"])
        #expect(ArrQualityGain.hints(from: br1080, to: remux4k).contains("1080p → 4K"))
        #expect(ArrQualityGain.hints(from: br1080, to: remux4k).contains("Lossless video & audio"))
        #expect(ArrQualityGain.hints(from: br1080, to: br1080) == ["Better release of the same tier"])
    }
}
