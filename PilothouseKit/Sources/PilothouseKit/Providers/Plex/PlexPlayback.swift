import Foundation

/// What Plex's universal transcoder will do for a playback request
/// (`GET /video/:/transcode/universal/decision`).
public struct PlexDecision: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// Original file, no server work.
        case directPlay
        /// Remux: video copied, audio copied or converted (path B).
        case directStream
        /// Video re-encoded.
        case transcode
    }

    public var generalCode: Int?
    public var generalText: String?
    public var directPlayCode: Int?
    public var directPlayText: String?
    public var transcodeCode: Int?
    public var transcodeText: String?
    /// Part-level decision: "directplay", "copy" or "transcode".
    public var partDecision: String?
    public var videoDecision: String?      // "copy" / "transcode"
    public var audioDecision: String?      // "copy" / "transcode"
    public var subtitleDecision: String?   // "burn" / "copy" / "transcode" / nil
    public var container: String?
    public var `protocol`: String?
    public var videoCodec: String?
    public var audioCodec: String?

    public init(generalCode: Int? = nil, generalText: String? = nil, directPlayCode: Int? = nil, directPlayText: String? = nil,
                transcodeCode: Int? = nil, transcodeText: String? = nil, partDecision: String? = nil, videoDecision: String? = nil,
                audioDecision: String? = nil, subtitleDecision: String? = nil, container: String? = nil, protocol: String? = nil,
                videoCodec: String? = nil, audioCodec: String? = nil) {
        self.generalCode = generalCode; self.generalText = generalText; self.directPlayCode = directPlayCode
        self.directPlayText = directPlayText; self.transcodeCode = transcodeCode; self.transcodeText = transcodeText
        self.partDecision = partDecision; self.videoDecision = videoDecision; self.audioDecision = audioDecision
        self.subtitleDecision = subtitleDecision; self.container = container; self.protocol = `protocol`
        self.videoCodec = videoCodec; self.audioCodec = audioCodec
    }

    public var kind: Kind {
        if partDecision == "directplay" { return .directPlay }
        if videoDecision == "transcode" || subtitleDecision == "burn" { return .transcode }
        return .directStream
    }
    /// The audio is converted (e.g. TrueHD → E-AC-3) while the video is copied.
    public var convertsAudio: Bool { audioDecision == "transcode" }
    /// Plex accepted the request (1000 = direct play OK, 1001 = conversion OK).
    public var isPlayable: Bool { (generalCode ?? 1000) < 2000 }

    /// Badge label for the player overlay.
    public var label: String {
        switch kind {
        case .directPlay: "Direct"
        case .directStream: "Remux"
        case .transcode: "Transcode"
        }
    }

    public static func parse(_ json: JSONValue) -> PlexDecision {
        let c = PlexMapping.container(json)
        let media = c["Metadata"]?[0]?["Media"]?.arrayValue ?? []
        let chosen = media.first { $0["selected"]?.boolValue == true } ?? media.first
        let part = chosen?["Part"]?.arrayValue?.first { $0["selected"]?.boolValue == true } ?? chosen?["Part"]?[0]
        let streams = part?["Stream"]?.arrayValue ?? []
        func decision(_ type: Int) -> JSONValue? {
            let ofType = streams.filter { $0["streamType"]?.intValue == type && $0["decision"] != nil }
            return ofType.first { $0["selected"]?.boolValue == true } ?? ofType.first
        }
        let v = decision(1), a = decision(2), s = decision(3)
        return PlexDecision(
            generalCode: c["generalDecisionCode"]?.intValue, generalText: c["generalDecisionText"]?.stringValue,
            directPlayCode: c["directPlayDecisionCode"]?.intValue, directPlayText: c["directPlayDecisionText"]?.stringValue,
            transcodeCode: c["transcodeDecisionCode"]?.intValue, transcodeText: c["transcodeDecisionText"]?.stringValue,
            partDecision: part?["decision"]?.stringValue, videoDecision: v?["decision"]?.stringValue,
            audioDecision: a?["decision"]?.stringValue, subtitleDecision: s?["decision"]?.stringValue,
            container: part?["container"]?.stringValue ?? chosen?["container"]?.stringValue,
            protocol: part?["protocol"]?.stringValue ?? chosen?["protocol"]?.stringValue,
            videoCodec: v?["codec"]?.stringValue, audioCodec: a?["codec"]?.stringValue)
    }
}

/// Thrown by `PlexProvider.playbackURL` when only a video re-encode would work but
/// `MSStreamOptions.allowVideoTranscode` is false (the player should use its lossless engine instead).
public enum PlexPlaybackError: LocalizedError, Sendable, Equatable {
    case videoTranscodeRequired(PlexDecision)
    case noPlayableMedia
    case unplayable(String)

    public var errorDescription: String? {
        switch self {
        case .videoTranscodeRequired(let d): "Plex would need to re-encode the video (\(d.transcodeText ?? "unsupported format"))."
        case .noPlayableMedia: "This item has no playable file."
        case .unplayable(let reason): reason
        }
    }
}

/// Pure playback planning shared by `PlexProvider` and tests.
public enum PlexPlayback {

    /// Media version and part to play for `options`.
    static func select(_ item: MSItem, options: MSStreamOptions) -> (mediaIndex: Int, media: MSMedia, part: MSPart)? {
        let idx = options.mediaID.flatMap { id in item.media.firstIndex { $0.id == id } } ?? 0
        guard item.media.indices.contains(idx), let part = item.media[idx].parts.first else { return nil }
        return (idx, item.media[idx], part)
    }

    /// The audio stream that will play: explicit choice, else the server's remembered one, else default, else first.
    public static func audioStream(in part: MSPart, options: MSStreamOptions) -> MSStream? {
        let audio = part.audio
        if let id = options.audioStreamID, let s = audio.first(where: { $0.id == id }) { return s }
        return audio.first { $0.isSelected } ?? audio.first { $0.isDefault } ?? audio.first
    }

    /// The subtitle that will show. `nil` / `"0"` in the options means none.
    public static func subtitleStream(in part: MSPart, options: MSStreamOptions) -> MSStream? {
        guard let id = options.subtitleStreamID, id != "0", !id.isEmpty else { return nil }
        return part.subtitles.first { $0.id == id }
    }

    /// Path A: the original file plays natively (container, codecs, resolution, HDR, bitrate and subtitle all OK).
    ///
    /// Text subtitles don't prevent direct play: sidecar files are fetched with `subtitleURL` and rendered by the
    /// player. Image subtitles (and anything to burn) need the server.
    public static func canDirectPlay(media: MSMedia, part: MSPart, options: MSStreamOptions, capabilities caps: MSClientCapabilities) -> Bool {
        if options.burnSubtitles { return false }
        let container = (part.container ?? media.container ?? "").lowercased()
        guard caps.containers.map({ $0.lowercased() }).contains(container) else { return false }
        if let v = part.video {
            guard caps.videoCodecs.map({ PlaybackPlanner.normalize($0) }).contains(PlaybackPlanner.normalize(v.codec)) else { return false }
            if let w = v.width, w > caps.maxWidth + 16 { return false }
            if let h = v.height, h > caps.maxHeight + 16 { return false }
            switch v.dynamicRange ?? .sdr {
            case .dolbyVision: if !caps.supportsDolbyVision && !caps.supportsHDR { return false }
            case .hdr10, .hdr10Plus, .hlg: if !caps.supportsHDR { return false }
            case .sdr: break
            }
        }
        if let a = audioStream(in: part, options: options) {
            guard caps.audioCodecs.map({ $0.lowercased() }).contains(a.codec) else { return false }
        }
        if let s = subtitleStream(in: part, options: options), s.isImageSubtitle { return false }
        if let max = options.maxBitrateKbps, let br = media.bitrate, br > max { return false }
        return true
    }

    /// Audio codecs that can travel in an HLS MPEG-TS stream and that AVPlayer decodes.
    static let hlsAudioCodecs: Set<String> = ["aac", "ac3", "eac3"]

    /// Audio codecs declared to the transcoder for a source audio codec.
    ///
    /// PMS picks AAC as soon as it is in the list and a conversion is needed (verified on 1.43: TrueHD 5.1 with
    /// `eac3,ac3,aac` → AAC). So E-AC-3 is always the conversion target, and the source codec is only added when
    /// it can be copied as-is.
    static func hlsAudioTargets(sourceAudio: String?, capabilities caps: MSClientCapabilities) -> [String] {
        var out = ["eac3"]
        if let a = sourceAudio, a != "eac3", hlsAudioCodecs.contains(a), caps.audioCodecs.contains(a) { out.append(a) }
        return out
    }

    /// HLS segment container for a source video codec.
    ///
    /// AVPlayer drops HEVC video carried in MPEG-TS (verified: audio-only playback), so HEVC goes out as fragmented
    /// MP4 — PMS writes fMP4 segments with an `EXT-X-MAP` init header (`hvc1`) for `container=mp4`, while
    /// `container=fmp4` is ignored and still yields TS. H.264 keeps MPEG-TS, the container Plex's own Apple profiles use.
    public static func hlsContainer(sourceVideoCodec: String?, capabilities caps: MSClientCapabilities) -> String {
        PlaybackPlanner.normalize(sourceVideoCodec ?? "") == "hevc" && caps.videoCodecs.contains("hevc") ? "mp4" : "mpegts"
    }

    /// `X-Plex-Client-Profile-Extra`: what the Mac takes over HLS, so Plex copies the video instead of re-encoding it.
    public static func profileExtra(capabilities caps: MSClientCapabilities, sourceAudio: String?, container: String = "mpegts") -> String {
        let videoCodecs = ["hevc", "h264"].filter { $0 == "h264" || caps.videoCodecs.contains($0) }
        let audioCodecs = hlsAudioTargets(sourceAudio: sourceAudio, capabilities: caps).joined(separator: ",")
        var parts = [
            "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=\(container)"
                + "&videoCodec=\(videoCodecs.joined(separator: ","))&audioCodec=\(audioCodecs))",
            "add-transcode-target-audio-codec(type=videoProfile&context=streaming&protocol=hls&audioCodec=\(audioCodecs))",
            "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.width&value=\(caps.maxWidth))",
            "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.height&value=\(caps.maxHeight))",
            "add-limitation(scope=videoAudioCodec&scopeName=*&type=upperBound&name=audio.channels&value=\(caps.maxAudioChannels))",
        ]
        if !caps.supportsHDR {
            parts.append("add-limitation(scope=videoCodec&scopeName=hevc&type=upperBound&name=video.bitDepth&value=8)")
        }
        return parts.joined(separator: "+")
    }

    /// Query of `/video/:/transcode/universal/{decision,start.m3u8}` (both must carry the same session).
    ///
    /// PMS picks the audio and subtitle streams from the part's saved selection, not from `audioStreamID` /
    /// `subtitleStreamID` (verified on 1.43), so `PlexProvider` saves the choice with `PUT /library/parts/{id}` first;
    /// the ids are still sent for older servers.
    static func transcodeQuery(item: MSItem, mediaIndex: Int, part: MSPart, options: MSStreamOptions,
                               capabilities caps: MSClientCapabilities, sessionID: String,
                               client: PlexClientIdentity, token: String) -> [(String, String)] {
        let audio = audioStream(in: part, options: options)
        let subtitle = subtitleStream(in: part, options: options)
        let audioCopy = audio.map { hlsAudioCodecs.contains($0.codec) && caps.audioCodecs.contains($0.codec)
            && ($0.channels ?? 2) <= caps.maxAudioChannels } ?? true
        let burn = options.burnSubtitles && subtitle != nil
        var q: [(String, String)] = [
            ("hasMDE", "1"),
            ("path", "/library/metadata/\(item.id)"),
            ("mediaIndex", String(mediaIndex)),
            ("partIndex", "0"),
            ("protocol", "hls"),
            ("directPlay", "0"),
            ("directStream", options.allowVideoTranscode && burn ? "0" : "1"),
            ("directStreamAudio", audioCopy ? "1" : "0"),
            ("videoQuality", "100"),
            ("maxVideoBitrate", String(options.maxBitrateKbps ?? 200_000)),
            ("videoResolution", "\(caps.maxWidth)x\(caps.maxHeight)"),
            ("subtitles", burn ? "burn" : "none"),
            ("offset", String(Int(options.startAt.rounded(.down)))),
            ("fastSeek", "1"),
            ("session", sessionID),
            ("X-Plex-Session-Identifier", sessionID),
        ]
        if let audio { q.append(("audioStreamID", audio.id)) }
        q.append(("subtitleStreamID", burn ? subtitle!.id : "0"))
        q += client.parameters
        q.append(("X-Plex-Client-Profile-Name", "Generic"))
        q.append(("X-Plex-Client-Profile-Extra", profileExtra(capabilities: caps, sourceAudio: audio?.codec,
                                                                     container: hlsContainer(sourceVideoCodec: part.video?.codec, capabilities: caps))))
        if !token.isEmpty { q.append(("X-Plex-Token", token)) }
        return q
    }
}
