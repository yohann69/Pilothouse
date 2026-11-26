import Foundation
import Testing
@testable import PilothouseKit

@Suite("PlaybackPlanner")
struct PlaybackPlannerTests {
    func v(_ codec: String, w: Int = 1920, h: Int = 1080, range: MSDynamicRange = .sdr, dv: Int? = nil) -> MSStream {
        MSStream(id: "v", type: .video, codec: codec, displayTitle: "video", width: w, height: h, dynamicRange: range, doviProfile: dv)
    }
    func a(_ codec: String, lang: String = "eng", ch: Int = 6, title: String? = nil, id: String? = nil, def: Bool = false) -> MSStream {
        MSStream(id: id ?? "a-\(codec)-\(lang)", type: .audio, codec: codec, languageCode: lang, title: title, displayTitle: "\(codec) \(lang)", channels: ch, isDefault: def)
    }
    func s(_ codec: String, lang: String = "eng", forced: Bool = false, sdh: Bool = false) -> MSStream {
        MSStream(id: "s-\(codec)-\(lang)-\(forced)", type: .subtitle, codec: codec, languageCode: lang, displayTitle: codec, isForced: forced, isHearingImpaired: sdh)
    }
    func part(_ container: String, _ streams: [MSStream]) -> MSPart { MSPart(id: "p", container: container, streams: streams) }

    let auto = PlaybackPlanner(losslessAvailable: true)

    @Test func mp4H264AACIsNative() {
        let p = part("mp4", [v("h264"), a("aac", ch: 2)])
        #expect(auto.plan(part: p, audio: p.audio.first, subtitle: nil).path == .native)
    }

    @Test func mkvHEVCWithEAC3IsRemux() {
        let p = part("mkv", [v("hevc", range: .hdr10), a("eac3")])
        let plan = auto.plan(part: p, audio: p.audio.first, subtitle: nil)
        #expect(plan.path == .remux)
        #expect(plan.audioConversion == nil)
    }

    @Test func trueHDRemuxConvertsAudio() {
        let p = part("mkv", [v("hevc"), a("truehd", ch: 8)])
        let plan = auto.plan(part: p, audio: p.audio.first, subtitle: nil)
        #expect(plan.path == .remux)
        #expect(plan.audioConversion == "TrueHD → E-AC-3")
    }

    @Test func maximumQualityGoesLosslessForTrueHD() {
        let planner = PlaybackPlanner(losslessAvailable: true, preference: .maximumQuality)
        let p = part("mkv", [v("hevc"), a("truehd", ch: 8)])
        #expect(planner.plan(part: p, audio: p.audio.first, subtitle: nil).path == .lossless)
        // ...but a native file stays native even in maximum quality.
        let n = part("mp4", [v("h264"), a("aac")])
        #expect(planner.plan(part: n, audio: n.audio.first, subtitle: nil).path == .native)
    }

    @Test func pgsSubtitlesNeedLossless() {
        let p = part("mkv", [v("hevc"), a("eac3"), s("pgs")])
        #expect(auto.plan(part: p, audio: p.audio.first, subtitle: p.subtitles.first).path == .lossless)
    }

    @Test func pgsWithoutLosslessFallsBackToBurnIn() {
        let planner = PlaybackPlanner(losslessAvailable: false)
        let p = part("mkv", [v("hevc"), a("eac3"), s("pgs")])
        let plan = planner.plan(part: p, audio: p.audio.first, subtitle: p.subtitles.first)
        #expect(plan.path == .transcode)
        #expect(plan.burnSubtitles)
    }

    @Test func dolbyVisionProfile7GoesLossless() {
        let p = part("mkv", [v("hevc", w: 3840, h: 2160, range: .dolbyVision, dv: 7), a("truehd")])
        #expect(auto.plan(part: p, audio: p.audio.first, subtitle: nil).path == .lossless)
    }

    @Test func alwaysNativeAvoidsLossless() {
        let planner = PlaybackPlanner(losslessAvailable: true, preference: .alwaysNative)
        let p = part("mkv", [v("hevc"), a("dts")])
        #expect(planner.plan(part: p, audio: p.audio.first, subtitle: nil).path == .remux)
    }

    @Test func exoticVideoGoesLossless() {
        let p = part("avi", [v("mpeg2video"), a("mp3")])
        #expect(auto.plan(part: p, audio: p.audio.first, subtitle: nil).path == .lossless)
    }

    // MARK: Track rules

    @Test func picksPreferredAudioLanguageWithMostChannels() {
        var prefs = TrackPreferences()
        prefs.audioLanguages = ["fr"]
        let p = part("mkv", [v("hevc"), a("eac3", lang: "eng", ch: 6, def: true), a("ac3", lang: "fre", ch: 2, id: "fr2"), a("eac3", lang: "fra", ch: 6, id: "fr6"),
                              a("ac3", lang: "fre", ch: 2, title: "Commentaire réalisateur", id: "comm")])
        #expect(prefs.select(in: p).audio?.id == "fr6")
    }

    @Test func subtitlesWhenForeign() {
        var prefs = TrackPreferences()
        prefs.audioLanguages = ["fre"]
        prefs.subtitleMode = .whenForeign
        // Only English audio available → French subtitles.
        let p = part("mkv", [v("hevc"), a("eac3", lang: "eng"), s("srt", lang: "fre"), s("srt", lang: "fre", forced: true)])
        let sel = prefs.select(in: p)
        #expect(sel.subtitle?.languageCode == "fre")
        #expect(sel.subtitle?.isForced == false)
        // French audio available → only forced French subtitles.
        let q = part("mkv", [v("hevc"), a("eac3", lang: "fre"), s("srt", lang: "fre"), s("srt", lang: "fre", forced: true)])
        #expect(prefs.select(in: q).subtitle?.isForced == true)
    }

    @Test func subtitlesOff() {
        var prefs = TrackPreferences()
        prefs.subtitleMode = .off
        let p = part("mkv", [v("hevc"), a("eac3"), s("srt")])
        #expect(prefs.select(in: p).subtitle == nil)
    }

    @Test func normalizesLanguages() {
        #expect(TrackPreferences.normalizeLanguage("fr") == "fre")
        #expect(TrackPreferences.normalizeLanguage("FRA") == "fre")
        #expect(TrackPreferences.normalizeLanguage("eng") == "eng")
        #expect(TrackPreferences.normalizeLanguage(nil) == nil)
    }
}
