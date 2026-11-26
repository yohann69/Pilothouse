import Foundation

/// A timed text subtitle cue.
public struct SubtitleCue: Sendable, Hashable {
    public var start: TimeInterval
    public var end: TimeInterval
    /// Plain text (tags stripped), lines separated by "\n".
    public var text: String
    /// Whether the cue had italic markup (rendered italic as a whole).
    public var italic: Bool
}

/// Parses SRT and WebVTT into cues, with O(log n) lookup and a user offset.
public struct SubtitleTrack: Sendable {
    public private(set) var cues: [SubtitleCue]

    public init(cues: [SubtitleCue]) { self.cues = cues.sorted { $0.start < $1.start } }

    public init?(data: Data) {
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let parsed = Self.parse(text)
        guard !parsed.isEmpty else { return nil }
        self.init(cues: parsed)
    }

    static func parse(_ text: String) -> [SubtitleCue] {
        var out: [SubtitleCue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timingIndex].components(separatedBy: "-->")
            guard parts.count == 2, let s = time(parts[0]), let e = time(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]) else { continue }
            let body = lines[(timingIndex + 1)...].joined(separator: "\n")
            guard !body.isEmpty else { continue }
            let italic = body.contains("<i>") || body.contains("{\\i1}")
            out.append(SubtitleCue(start: s, end: e, text: strip(body), italic: italic))
        }
        return out
    }

    /// "00:01:02,345", "01:02.345" or "1:02:03.4".
    static func time(_ raw: String) -> TimeInterval? {
        let t = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let comps = t.split(separator: ":").map(String.init)
        guard (2...3).contains(comps.count) else { return nil }
        var total = 0.0
        for c in comps { guard let v = Double(c) else { return nil }; total = total * 60 + v }
        return total
    }

    static func strip(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
        return out.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    /// Cues visible at `time`, after applying `offset` (positive = subtitles later).
    public func cues(at time: TimeInterval, offset: TimeInterval = 0) -> [SubtitleCue] {
        let t = time - offset
        // Binary search for the last cue starting at or before t.
        var lo = 0, hi = cues.count - 1, idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard idx >= 0 else { return [] }
        var result: [SubtitleCue] = []
        var i = idx
        // Overlapping cues: walk back a few.
        while i >= 0 && i > idx - 4 {
            if cues[i].start <= t && cues[i].end > t { result.insert(cues[i], at: 0) }
            i -= 1
        }
        return result
    }
}
