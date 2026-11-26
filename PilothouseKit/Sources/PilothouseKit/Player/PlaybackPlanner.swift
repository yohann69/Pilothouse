import Foundation

/// How a title will be played (roadmap §5.2).
public enum PlaybackPath: String, Sendable, Hashable, Codable {
    /// Original file in AVPlayer.
    case native
    /// Server remux to HLS (video copied, audio converted if needed) in AVPlayer.
    case remux
    /// Original file in the lossless engine (mpv).
    case lossless
    /// Full server transcode (video re-encoded) — last resort.
    case transcode

    public var badge: String {
        switch self { case .native: "Direct"; case .remux: "Remux"; case .lossless: "Lossless"; case .transcode: "Transcode" }
    }
}

/// User preference for choosing the engine.
public enum PlaybackPreference: String, Sendable, Hashable, Codable, CaseIterable {
    case automatic, alwaysNative, maximumQuality
}

/// Result of planning: the path plus human-readable reasons shown in the info overlay.
public struct PlaybackPlan: Sendable, Hashable {
    public var path: PlaybackPath
    public var reasons: [String]
    /// Audio that will be converted on the remux path ("TrueHD → E-AC-3").
    public var audioConversion: String?
    /// Whether the chosen subtitle must be burned in (transcode path only).
    public var burnSubtitles: Bool
}

/// Decides the playback path for a media part (roadmap §5.3). Pure and deterministic.
public struct PlaybackPlanner: Sendable {
    public var capabilities: MSClientCapabilities
    /// Whether the lossless engine is available in this build.
    public var losslessAvailable: Bool
    public var preference: PlaybackPreference

    public init(capabilities: MSClientCapabilities = .init(), losslessAvailable: Bool, preference: PlaybackPreference = .automatic) {
        self.capabilities = capabilities; self.losslessAvailable = losslessAvailable; self.preference = preference
    }

    /// Codecs AVPlayer decodes natively, by normalized name.
    static let nativeVideo: Set<String> = ["h264", "avc", "avc1", "hevc", "h265", "hvc1", "hev1", "av1", "mpeg4", "prores"]
    static let nativeAudio: Set<String> = ["aac", "ac3", "eac3", "ec-3", "alac", "flac", "mp3", "opus", "pcm", "lpcm", "pcm_s16le", "pcm_s24le"]
    static let nativeContainers: Set<String> = ["mp4", "m4v", "mov", "m4a", "mp3", "aac", "flac"]
    static let textSubtitles: Set<String> = ["srt", "subrip", "webvtt", "vtt", "mov_text", "tx3g", "text"]
    /// Audio codecs the remux path converts (AVPlayer can't decode them).
    static let convertedAudio: [String: String] = ["truehd": "E-AC-3", "mlp": "E-AC-3", "dts": "E-AC-3", "dca": "E-AC-3", "dts-hd": "E-AC-3", "pcm_bluray": "E-AC-3", "vorbis": "AAC", "wmapro": "AAC", "wmav2": "AAC"]

    public func plan(part: MSPart, audio: MSStream?, subtitle: MSStream?) -> PlaybackPlan {
        var reasons: [String] = []
        let container = (part.container ?? "").lowercased()
        let video = part.video
        let videoCodec = video?.codec.lowercased() ?? ""
        let audioCodec = audio?.codec.lowercased() ?? part.audio.first?.codec.lowercased() ?? ""

        let videoOK = video == nil || (Self.nativeVideo.contains(videoCodec) && capabilities.videoCodecs.contains(where: { Self.normalize($0) == Self.normalize(videoCodec) }))
        let audioOK = audioCodec.isEmpty || Self.nativeAudio.contains(audioCodec)
        let containerOK = Self.nativeContainers.contains(container)
        let subOK = subtitle == nil || Self.textSubtitles.contains(subtitle!.codec)
        let dvProfile = video?.doviProfile
        // Dolby Vision profile 7 (dual layer) isn't decodable by AVFoundation.
        let dvOK = !(video?.dynamicRange == .dolbyVision && dvProfile == 7)
        let tooBig = (video?.width ?? 0) > capabilities.maxWidth || (video?.height ?? 0) > capabilities.maxHeight

        if !videoOK { reasons.append("Video codec \(videoCodec.uppercased()) isn't supported natively") }
        if !audioOK { reasons.append("Audio codec \(audioCodec.uppercased()) isn't supported natively") }
        if !containerOK { reasons.append("Container \(container.isEmpty ? "unknown" : container.uppercased()) isn't supported natively") }
        if !subOK { reasons.append("\(subtitle!.codec.uppercased()) subtitles are image-based or styled") }
        if !dvOK { reasons.append("Dolby Vision profile 7 needs the lossless engine") }
        if tooBig { reasons.append("Resolution exceeds this display") }

        // Maximum quality: anything not natively perfect goes lossless.
        if preference == .maximumQuality && losslessAvailable && !(videoOK && audioOK && containerOK && subOK && dvOK) {
            return PlaybackPlan(path: .lossless, reasons: reasons + ["Maximum quality is preferred"], audioConversion: nil, burnSubtitles: false)
        }

        // A: everything native.
        if videoOK && audioOK && containerOK && subOK && dvOK && !tooBig {
            return PlaybackPlan(path: .native, reasons: ["Everything plays natively"], audioConversion: nil, burnSubtitles: false)
        }

        // B: video can be copied; container/audio fixed by the server. Image subtitles need lossless.
        let remuxable = videoOK && dvOK && !tooBig
        let conversion = audioOK ? nil : "\(Self.label(audioCodec)) → \(Self.convertedAudio[audioCodec] ?? "AAC")"
        if remuxable && (subOK || !losslessAvailable) && preference != .maximumQuality {
            if subOK || preference == .alwaysNative {
                return PlaybackPlan(path: .remux, reasons: reasons, audioConversion: conversion, burnSubtitles: false)
            }
        }

        // C: lossless engine for everything else.
        if losslessAvailable && preference != .alwaysNative {
            return PlaybackPlan(path: .lossless, reasons: reasons, audioConversion: nil, burnSubtitles: false)
        }

        // Last resort: server transcode (burn image subtitles).
        if remuxable && subOK {
            return PlaybackPlan(path: .remux, reasons: reasons, audioConversion: conversion, burnSubtitles: false)
        }
        return PlaybackPlan(path: .transcode, reasons: reasons + ["Falling back to a server transcode"],
                            audioConversion: conversion, burnSubtitles: !subOK)
    }

    static func normalize(_ c: String) -> String {
        switch c.lowercased() {
        case "h265", "hvc1", "hev1": "hevc"
        case "avc", "avc1": "h264"
        default: c.lowercased()
        }
    }

    static func label(_ codec: String) -> String {
        switch codec {
        case "truehd", "mlp": "TrueHD"
        case "dts", "dca": "DTS"
        case "eac3": "E-AC-3"
        case "ac3": "AC-3"
        default: codec.uppercased()
        }
    }
}

// MARK: - Track selection rules (PLAY-A2, PLAY-S2)

/// Language preferences, globally or per show.
public struct TrackPreferences: Codable, Sendable, Hashable {
    /// Preferred audio languages in order (ISO 639-2, e.g. ["fre", "eng"]). Empty = server default.
    public var audioLanguages: [String] = []
    /// Prefer the original-language track over dubs.
    public var preferOriginalAudio = false
    public enum SubtitleMode: String, Codable, Sendable, CaseIterable {
        /// Server default.
        case automatic
        /// Only forced subtitles in my language.
        case forcedOnly
        /// My language whenever audio isn't in my language.
        case whenForeign
        /// Always my language.
        case always
        /// Never.
        case off
    }
    public var subtitleMode: SubtitleMode = .whenForeign
    public var subtitleLanguages: [String] = []
    public var preferSDH = false

    public init() {}

    /// Normalize ISO 639-1/2 variants ("fr", "fra", "fre" → "fre").
    public static func normalizeLanguage(_ code: String?) -> String? {
        guard let c = code?.lowercased(), !c.isEmpty else { return nil }
        let map: [String: String] = ["fr": "fre", "fra": "fre", "en": "eng", "de": "ger", "deu": "ger", "es": "spa", "it": "ita",
                                     "ja": "jpn", "pt": "por", "nl": "dut", "nld": "dut", "zh": "chi", "zho": "chi", "ko": "kor",
                                     "ru": "rus", "sv": "swe", "da": "dan", "no": "nor", "nb": "nor", "fi": "fin", "pl": "pol"]
        return map[c] ?? c
    }

    /// Choose audio and subtitle streams for a part.
    public func select(in part: MSPart) -> (audio: MSStream?, subtitle: MSStream?) {
        let audios = part.audio
        var audio: MSStream? = audios.first { $0.isSelected } ?? audios.first { $0.isDefault } ?? audios.first
        let prefs = audioLanguages.compactMap(Self.normalizeLanguage)
        if preferOriginalAudio, let first = audios.first {
            audio = first
        } else {
            for lang in prefs {
                // Prefer the best (most channels, non-commentary) track in that language.
                let candidates = audios.filter { Self.normalizeLanguage($0.languageCode) == lang && !($0.title ?? "").localizedCaseInsensitiveContains("comment") }
                if let best = candidates.max(by: { ($0.channels ?? 0) < ($1.channels ?? 0) }) { audio = best; break }
            }
        }
        let audioLang = Self.normalizeLanguage(audio?.languageCode)
        let subLangs = (subtitleLanguages.isEmpty ? prefs : subtitleLanguages.compactMap(Self.normalizeLanguage))
        let subs = part.subtitles
        func pick(forced: Bool?) -> MSStream? {
            for lang in subLangs {
                let inLang = subs.filter { Self.normalizeLanguage($0.languageCode) == lang && (forced == nil || $0.isForced == forced!) }
                if let s = inLang.first(where: { $0.isHearingImpaired == preferSDH }) ?? inLang.first { return s }
            }
            return nil
        }
        let subtitle: MSStream?
        switch subtitleMode {
        case .automatic: subtitle = subs.first { $0.isSelected } ?? subs.first { $0.isDefault && $0.isForced }
        case .off: subtitle = nil
        case .always: subtitle = pick(forced: false) ?? pick(forced: nil)
        case .forcedOnly: subtitle = pick(forced: true)
        case .whenForeign:
            let foreign = audioLang != nil && !subLangs.isEmpty && !subLangs.contains(audioLang!)
            subtitle = foreign ? (pick(forced: false) ?? pick(forced: nil)) : pick(forced: true)
        }
        return (audio, subtitle)
    }
}
