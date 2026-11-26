import Foundation

/// Builds the `DeviceProfile` sent with `POST /Items/{id}/PlaybackInfo`, declaring what the Mac decodes natively
/// so the server direct-plays when it can and otherwise only remuxes (video copied, audio converted if needed).
enum JellyfinDeviceProfile {
    /// Audio codecs the HLS (fMP4) remux may produce; AVPlayer handles all three, E-AC-3 keeps Atmos.
    static let hlsAudioCodecs = ["eac3", "ac3", "aac"]

    static func build(_ caps: MSClientCapabilities, maxBitrate: Int, burnSubtitles: Bool, allowVideoTranscode: Bool) -> JSONValue {
        let videoCodecs = caps.videoCodecs.map { $0.lowercased() }
        let audioCodecs = caps.audioCodecs.map { $0.lowercased() }
        let containers = caps.containers.map { $0.lowercased() }
        // Transcode targets: prefer HEVC (keeps 10-bit/HDR when copying), then H.264.
        let hlsVideo = ["hevc", "h264"].filter { videoCodecs.contains($0) }
        var hlsAudio = hlsAudioCodecs.filter { audioCodecs.contains($0) }
        if hlsAudio.isEmpty { hlsAudio = ["aac"] }

        var rangeTypes = ["SDR"]
        if caps.supportsHDR { rangeTypes += ["HDR10", "HDR10Plus", "HLG"] }
        if caps.supportsDolbyVision { rangeTypes += ["DOVI", "DOVIWithHDR10", "DOVIWithHLG", "DOVIWithSDR", "DOVIWithHDR10Plus"] }

        var subtitleProfiles: [JSONValue] = []
        let subs = Set(caps.subtitleFormats.map { $0.lowercased() })
        if subs.contains("srt") || subs.contains("subrip") { subtitleProfiles.append(["Format": "srt", "Method": "External"]) }
        if subs.contains("webvtt") || subs.contains("vtt") {
            subtitleProfiles.append(["Format": "vtt", "Method": "External"])
            subtitleProfiles.append(["Format": "vtt", "Method": "Hls"])
        }
        // Styled subtitles are fetched as sidecars and rendered by the player (never burned in by default).
        subtitleProfiles.append(["Format": "ass", "Method": "External"])
        subtitleProfiles.append(["Format": "ssa", "Method": "External"])
        if subs.contains("mov_text") || subs.contains("tx3g") { subtitleProfiles.append(["Format": "mov_text", "Method": "Embed"]) }
        if burnSubtitles {
            for f in ["pgssub", "dvdsub", "dvbsub", "pgs"] { subtitleProfiles.append(["Format": .string(f), "Method": "Encode"]) }
        }

        let videoConditions: [JSONValue] = [
            ["Condition": "LessThanEqual", "Property": "Width", "Value": .string(String(caps.maxWidth)), "IsRequired": false],
            ["Condition": "LessThanEqual", "Property": "Height", "Value": .string(String(caps.maxHeight)), "IsRequired": false],
            ["Condition": "EqualsAny", "Property": "VideoRangeType", "Value": .string(rangeTypes.joined(separator: "|")), "IsRequired": false]
        ]

        var transcoding: JSONValue = [
            "Container": "mp4", "Type": "Video", "Protocol": "hls", "Context": "Streaming",
            "VideoCodec": .string(hlsVideo.joined(separator: ",")), "AudioCodec": .string(hlsAudio.joined(separator: ",")),
            "MaxAudioChannels": .string(String(caps.maxAudioChannels)), "MinSegments": 1, "SegmentLength": 6,
            "BreakOnNonKeyFrames": true, "CopyTimestamps": true, "EnableSubtitlesInManifest": false
        ]
        if !allowVideoTranscode { transcoding["EnableVideoTranscoding"] = false } // honoured by Emby; Jellyfin ignores it

        return [
            "Name": "Pilothouse",
            "MaxStreamingBitrate": .number(Double(maxBitrate)),
            "MaxStaticBitrate": .number(Double(maxBitrate)),
            "MusicStreamingTranscodingBitrate": 320_000,
            "DirectPlayProfiles": [
                ["Container": .string(containers.joined(separator: ",")), "Type": "Video",
                 "VideoCodec": .string(videoCodecs.joined(separator: ",")), "AudioCodec": .string(audioCodecs.joined(separator: ","))],
                ["Container": "mp3,aac,m4a,m4b,flac,alac,wav,aiff,opus,ogg", "Type": "Audio"]
            ],
            "TranscodingProfiles": [
                transcoding,
                ["Container": "mp4", "Type": "Audio", "Protocol": "hls", "Context": "Streaming", "AudioCodec": "aac",
                 "MaxAudioChannels": "2", "MinSegments": 1, "BreakOnNonKeyFrames": true]
            ],
            "ContainerProfiles": [],
            "CodecProfiles": [
                ["Type": "Video", "Codec": "h264", "Conditions": .array(videoConditions)],
                ["Type": "Video", "Codec": "hevc", "Conditions": .array(videoConditions)],
                ["Type": "VideoAudio", "Conditions": [
                    ["Condition": "LessThanEqual", "Property": "AudioChannels", "Value": .string(String(caps.maxAudioChannels)), "IsRequired": false]
                ]]
            ],
            "SubtitleProfiles": .array(subtitleProfiles),
            "ResponseProfiles": [["Type": "Video", "Container": "m4v", "MimeType": "video/mp4"]]
        ]
    }

    /// Transcode reasons that mean the video itself would be re-encoded (anything else is a remux / audio conversion).
    static let videoTranscodeReasons: Set<String> = [
        "VideoCodecNotSupported", "VideoProfileNotSupported", "VideoLevelNotSupported", "VideoResolutionNotSupported",
        "VideoBitDepthNotSupported", "VideoFramerateNotSupported", "RefFramesNotSupported", "AnamorphicVideoNotSupported",
        "InterlacedVideoNotSupported", "VideoBitrateNotSupported", "VideoRangeTypeNotSupported", "VideoCodecTagNotSupported",
        "SubtitleCodecNotSupported", "ContainerBitrateExceedsLimit", "DirectPlayError", "UnknownVideoStreamInfo"
    ]

    /// Reasons parsed from a `TranscodingUrl` (`TranscodeReasons=A,B`).
    static func transcodeReasons(in url: String) -> [String] {
        guard let comps = URLComponents(string: url.hasPrefix("http") ? url : "http://x" + url),
              let v = comps.queryItems?.first(where: { $0.name.lowercased() == "transcodereasons" })?.value else { return [] }
        return v.split(separator: ",").map { String($0) }
    }
}
