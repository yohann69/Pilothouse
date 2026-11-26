import Foundation

/// Builds synthetic release / file names that keep the technical tokens of the original
/// (resolution, source, codec, audio, language) and nothing else.
public enum ReleaseNames {
    static let tokenRegex = try! NSRegularExpression(pattern: #"(?i)(?<![A-Za-z0-9])(2160p|1080p|720p|576p|480p|4K|UHD|4KLight|HDLight|BluRay|Blu-Ray|BDRip|BRRip|REMUX|WEB-DL|WEBDL|WEBRip|WEB|HDTV|DVDRip|HDRip|AMZN|NF|DSNP|ATVP|HMAX|HDR10Plus|HDR10\+|HDR10|HDR|DV|DoVi|x264|x265|H\.?264|H\.?265|HEVC|AVC|AV1|10bit|AAC|AC3|EAC3|DDP?5\.1|DDP?2\.0|DDP|DTS-HD(?:\.MA)?|DTS|TrueHD|Atmos|FLAC|OPUS|7\.1|5\.1|MULTi|VFF|VFQ|VFI|VF2|VOSTFR|TRUEFRENCH|FRENCH|ENGLISH|PROPER|REPACK|iNTERNAL)(?![A-Za-z0-9])"#)
    static let episodeRegex = try! NSRegularExpression(pattern: #"(?i)(?<![A-Za-z0-9])S(\d{1,2})(?:E(\d{1,3}))?(?:-?E(\d{1,3}))?(?![0-9])"#)
    public static let groups = ["SYNTH", "FIXTURE", "DEMO", "SAMPLE"]

    public static func qualityTokens(_ s: String) -> [String] {
        let ns = s as NSString
        var seen = Set<String>()
        var out: [String] = []
        for m in tokenRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let t = ns.substring(with: m.range)
            if seen.insert(t.lowercased()).inserted { out.append(t) }
        }
        return out
    }

    /// `S01`, `S01E02` or `S01E02E03` if present.
    public static func episodeTag(_ s: String) -> String? {
        let ns = s as NSString
        guard let m = episodeRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range).uppercased()
    }

    public static func seasonEpisode(_ s: String) -> (Int, Int?)? {
        let ns = s as NSString
        guard let m = episodeRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              let season = Int(ns.substring(with: m.range(at: 1))) else { return nil }
        let ep = m.range(at: 2).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 2)))
        return (season, ep)
    }

    /// A release name in the same style (spaces or dots) as `original`.
    public static func make(title: String, year: Int?, original: String, group: Int = 0, episode: String? = nil) -> String {
        let dotted = !original.contains(" ")
        var tokens = qualityTokens(original)
        if tokens.isEmpty { tokens = ["1080p", "WEB-DL", "x264"] }
        var parts = [dotted ? Scrubber.plain(title).replacingOccurrences(of: " ", with: ".") : title]
        if let year { parts.append(dotted ? "\(year)" : "(\(year))") }
        if let tag = episode ?? episodeTag(original) { parts.append(tag) }
        parts += tokens
        return parts.joined(separator: dotted ? "." : " ") + "-" + groups[group % groups.count]
    }

    public static func fileExtension(_ s: String) -> String? {
        guard let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) <= 5 else { return nil }
        let ext = s[s.index(after: dot)...]
        guard !ext.isEmpty, ext.allSatisfy({ $0.isLetter || $0.isNumber }), ext.contains(where: \.isLetter),
              !["1", "0", "264", "265"].contains(String(ext)) else { return nil }
        let known: Set<String> = ["mkv", "mp4", "avi", "m4v", "ts", "srt", "ass", "sub", "idx", "nfo", "txt", "jpg", "png", "mp3", "flac", "m4a", "iso", "nzb", "torrent", "sfv", "exe", "zip", "rar"]
        return known.contains(ext.lowercased()) ? String(ext) : nil
    }

    public static func sortTitle(_ t: String) -> String {
        var s = Scrubber.plain(t).lowercased()
        for a in ["the ", "a ", "an "] where s.hasPrefix(a) { s.removeFirst(a.count) }
        return s
    }

    public static func cleanTitle(_ t: String) -> String { Scrubber.plain(t).lowercased().replacingOccurrences(of: " ", with: "") }

    public static func slug(_ t: String) -> String { Scrubber.plain(t).lowercased().replacingOccurrences(of: " ", with: "-") }

    /// Folder-safe title ("Dune: Part Two" → "Dune - Part Two").
    public static func folder(_ t: String) -> String {
        t.replacingOccurrences(of: ": ", with: " - ").replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "?", with: "")
    }
}
