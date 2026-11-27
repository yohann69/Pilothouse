import Foundation
import Testing
@testable import PilothouseKit

@Suite("Lyrics")
struct LyricsTests {
    @Test func lineLRC() throws {
        let l = try #require(LyricsParser.lrc("[ti:Song]\n[00:01.50]First\n[00:04.00]Second\n[00:10.00][01:00.00]Chorus", source: "t"))
        #expect(l.timing == .line)
        #expect(l.lines.map(\.text) == ["First", "Second", "Chorus", "Chorus"])
        #expect(l.lines[0].start == 1.5 && l.lines[0].end == 4)
        #expect(l.lineIndex(at: 0.5) == nil && l.lineIndex(at: 5) == 1 && l.lineIndex(at: 61) == 3)
    }

    @Test func enhancedLRCWords() throws {
        let l = try #require(LyricsParser.lrc("[00:12.00]<00:12.00>Hello <00:12.50>world<00:13.20>\n[00:14.00]Next", source: "t"))
        #expect(l.timing == .word)
        #expect(l.lines[0].text == "Hello world")
        #expect(l.lines[0].words.map(\.text) == ["Hello ", "world"])
        #expect(l.lines[0].words[1].start == 12.5 && abs(l.lines[0].words[1].end - 13.2) < 0.001)
    }

    @Test func plainText() throws {
        let l = try #require(LyricsParser.lrc("Line one\nLine two", source: "t"))
        #expect(l.timing == .none && l.lines.count == 2)
    }

    @Test func krcWordsAreRelativeToTheLine() throws {
        let l = try #require(LyricsParser.krc("[ti:x]\n[1000,2000]<0,500,0>I <500,700,0>been\n[4000,1000]<0,1000,0>Next"))
        #expect(l.timing == .word)
        #expect(l.lines[0].text == "I been")
        #expect(l.lines[0].words[1].start == 1.5 && l.lines[0].words[1].end == 2.2)
        #expect(l.lines[1].start == 4)
    }

    @Test func lyricsfileYAML() throws {
        let yaml = """
        version: "1.0"
        metadata:
          title: Song
        lines:
        - text: "I been tryna call "
          start_ms: 27395
          end_ms: 28960
          words:
          - text: "I "
            start_ms: 27395
            end_ms: 27549
          - text: e
            start_ms: 27549
            end_ms: 28960
        - text: "Say \\"hi\\""
          start_ms: 30000
          end_ms: 31000
        """
        let l = try #require(LyricsParser.lyricsfile(yaml))
        #expect(l.timing == .word)
        #expect(l.lines.count == 2)
        #expect(l.lines[0].text == "I been tryna call")
        #expect(l.lines[0].words.map(\.text) == ["I ", "e"])
        #expect(l.lines[0].words[1].start == 27.549)
        #expect(l.lines[1].text == "Say \"hi\"" && l.lines[1].words.isEmpty)
    }

    #if canImport(Compression)
    @Test func krcDecryptRoundTrip() throws {
        // zlib(level 9) of "[1,2]<0,1,0>A", XOR'd with the key and prefixed with the 4-byte header, as Kugou serves it.
        let plain = Array("[1000,500]<0,500,0>Hi".utf8)
        let deflated = try #require(Self.zlib(plain))
        var bytes = deflated
        for i in bytes.indices { bytes[i] ^= KRC.key[i % KRC.key.count] }
        let b64 = Data(Array("krc1".utf8) + bytes).base64EncodedString()
        #expect(KRC.decrypt(base64: b64) == "[1000,500]<0,500,0>Hi")
    }

    /// Minimal zlib stream (stored block) so the test needs no compressor.
    static func zlib(_ data: [UInt8]) -> [UInt8]? {
        var out: [UInt8] = [0x78, 0x01, 0x01]
        let n = UInt16(data.count)
        out += [UInt8(n & 0xff), UInt8(n >> 8), UInt8(~n & 0xff), UInt8((~n) >> 8)]
        out += data
        var a: UInt32 = 1, b: UInt32 = 0
        for x in data { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        let adler = (b << 16) | a
        out += [UInt8(adler >> 24), UInt8((adler >> 16) & 0xff), UInt8((adler >> 8) & 0xff), UInt8(adler & 0xff)]
        return out
    }
    #endif

    /// Online sources; opt in with PILOTHOUSE_ONLINE_LYRICS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PILOTHOUSE_ONLINE_LYRICS"] != nil))
    func online() async throws {
        let s = LyricsService()
        let q = LyricsService.Query(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", duration: 200)
        let l = try #require(await s.lrclib(q))
        #expect(l.timing == .word && l.lines.count > 20)
        let k = try #require(await s.kugou(q))
        #expect(k.timing == .word && k.lines.count > 20)
        #expect(k.lines.contains { $0.text.localizedCaseInsensitiveContains("blinding") })
    }
}
