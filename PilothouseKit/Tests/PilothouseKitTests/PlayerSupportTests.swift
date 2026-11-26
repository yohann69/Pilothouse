import Foundation
import Testing
@testable import PilothouseKit

@Suite("Player support")
struct PlayerSupportTests {
    @Test func bifRoundTrip() throws {
        let imgs = (0..<5).map { Data("jpeg-\($0)".utf8) }
        let archive = try #require(BIFArchive(data: BIFArchive.make(images: imgs, intervalMS: 10_000)))
        #expect(archive.count == 5)
        #expect(archive.interval == 10)
        #expect(archive.image(at: 0) == imgs[0])
        #expect(archive.image(at: 25) == imgs[2])
        #expect(archive.image(at: 9_999) == imgs[4])
        #expect(BIFArchive(data: Data("nope".utf8)) == nil)
    }

    @Test func parsesSRT() throws {
        let srt = "1\r\n00:00:01,000 --> 00:00:04,000\r\nHello <i>world</i>\r\n\r\n2\r\n00:00:05,500 --> 00:00:07,000\r\nLine one\r\nLine two\r\n"
        let t = try #require(SubtitleTrack(data: Data(srt.utf8)))
        #expect(t.cues.count == 2)
        #expect(t.cues[0].text == "Hello world")
        #expect(t.cues[0].italic)
        #expect(t.cues(at: 2).first?.text == "Hello world")
        #expect(t.cues(at: 4.5).isEmpty)
        #expect(t.cues(at: 6).first?.text == "Line one\nLine two")
        // +1 s offset: subtitles appear later
        #expect(t.cues(at: 1.5, offset: 1).isEmpty)
        #expect(t.cues(at: 2.5, offset: 1).count == 1)
    }

    @Test func parsesWebVTT() throws {
        let vtt = "WEBVTT\n\n00:01.000 --> 00:03.000 align:middle\nShort timestamps\n\nnote-id\n01:00:00.000 --> 01:00:02.000\nHours &amp; more\n"
        let t = try #require(SubtitleTrack(data: Data(vtt.utf8)))
        #expect(t.cues.count == 2)
        #expect(t.cues(at: 2).first?.text == "Short timestamps")
        #expect(t.cues(at: 3601).first?.text == "Hours & more")
    }
}
