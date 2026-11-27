import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Compression)
import Compression
#endif

/// Song lyrics, timed per word when the source allows it, per line otherwise.
public struct Lyrics: Codable, Sendable, Hashable {
    public enum Timing: String, Codable, Sendable { case word, line, none }

    public struct Word: Codable, Sendable, Hashable {
        public var text: String
        public var start: TimeInterval
        public var end: TimeInterval
        public init(text: String, start: TimeInterval, end: TimeInterval) { self.text = text; self.start = start; self.end = end }
    }

    public struct Line: Codable, Sendable, Hashable, Identifiable {
        public var id: Int
        public var start: TimeInterval
        public var end: TimeInterval
        public var text: String
        public var words: [Word]
        public init(id: Int, start: TimeInterval, end: TimeInterval, text: String, words: [Word] = []) {
            self.id = id; self.start = start; self.end = end; self.text = text; self.words = words
        }
        /// Instrumental gaps are kept as empty lines (shown as a breathing "…").
        public var isGap: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public var lines: [Line]
    public var timing: Timing
    /// Where they came from ("LRCLIB", "Kugou", "Plex"…), for credit.
    public var source: String

    public init(lines: [Line], timing: Timing, source: String) { self.lines = lines; self.timing = timing; self.source = source }

    /// The line playing at `time` (nil before the first one).
    public func lineIndex(at time: TimeInterval) -> Int? {
        guard timing != .none, let first = lines.first, time >= first.start - 0.05 else { return nil }
        var lo = 0, hi = lines.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lines[mid].start <= time + 0.05 { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}

// MARK: - Parsers

public enum LyricsParser {
    /// LRC, including enhanced LRC word tags (`[00:12.34]<00:12.34>Word <00:12.80>next`).
    public static func lrc(_ text: String, source: String) -> Lyrics? {
        var lines: [Lyrics.Line] = []
        var plain: [String] = []
        var offset: TimeInterval = 0
        let linePattern = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#)
        let wordPattern = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>"#)
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("[offset:"), let v = Double(line.dropFirst(8).dropLast().trimmingCharacters(in: .whitespaces)) {
                offset = v / 1000; continue
            }
            let ns = line as NSString
            let stamps = linePattern.matches(in: line, range: NSRange(location: 0, length: ns.length))
            if stamps.isEmpty {
                if !line.isEmpty, !line.hasPrefix("[") { plain.append(line) }
                continue
            }
            // Leading stamps only (a line may repeat: [00:10.00][01:20.00]Chorus).
            var leading: [TimeInterval] = []
            var cursor = 0
            for m in stamps where m.range.location == cursor {
                leading.append(time(m, in: ns)); cursor = m.range.location + m.range.length
            }
            guard !leading.isEmpty else { continue }
            let body = ns.substring(from: cursor)
            // Word tags.
            let bodyNS = body as NSString
            let tags = wordPattern.matches(in: body, range: NSRange(location: 0, length: bodyNS.length))
            var words: [Lyrics.Word] = []
            var textOnly = body
            if !tags.isEmpty {
                textOnly = wordPattern.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: bodyNS.length), withTemplate: "")
                for (i, m) in tags.enumerated() {
                    let start = time(m, in: bodyNS) - offset
                    let from = m.range.location + m.range.length
                    let to = i + 1 < tags.count ? tags[i + 1].range.location : bodyNS.length
                    let w = bodyNS.substring(with: NSRange(location: from, length: max(0, to - from)))
                    if !w.isEmpty { words.append(Lyrics.Word(text: w, start: start, end: start)) }
                    else if let prev = words.indices.last { words[prev].end = start }   // a closing tag ends the previous word
                }
                for i in words.indices where words[i].end <= words[i].start {
                    words[i].end = i + 1 < words.count ? words[i + 1].start : words[i].start + 0.6
                }
            }
            for t in leading {
                lines.append(Lyrics.Line(id: 0, start: t - offset, end: 0, text: textOnly.trimmingCharacters(in: .whitespaces), words: leading.count == 1 ? words : []))
            }
        }
        if lines.isEmpty {
            guard !plain.isEmpty else { return nil }
            return Lyrics(lines: plain.enumerated().map { Lyrics.Line(id: $0.offset, start: 0, end: 0, text: $0.element) }, timing: .none, source: source)
        }
        lines.sort { $0.start < $1.start }
        return finish(lines, timing: lines.contains { !$0.words.isEmpty } ? .word : .line, source: source)
    }

    /// Kugou KRC (already decrypted): `[lineStart,lineDuration]<wordOffset,wordDuration,0>Word…`, times in ms, words relative to the line.
    public static func krc(_ text: String, source: String = "Kugou") -> Lyrics? {
        var lines: [Lyrics.Line] = []
        let head = try! NSRegularExpression(pattern: #"^\[(\d+),(\d+)\]"#)
        let word = try! NSRegularExpression(pattern: #"<(\d+),(\d+),\d+>([^<]*)"#)
        for raw in text.components(separatedBy: .newlines) {
            let ns = raw as NSString
            guard let h = head.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else { continue }
            let start = Double(ns.substring(with: h.range(at: 1)))! / 1000
            let dur = Double(ns.substring(with: h.range(at: 2)))! / 1000
            var words: [Lyrics.Word] = []
            for m in word.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let o = Double(ns.substring(with: m.range(at: 1)))! / 1000
                let d = Double(ns.substring(with: m.range(at: 2)))! / 1000
                words.append(Lyrics.Word(text: ns.substring(with: m.range(at: 3)), start: start + o, end: start + o + d))
            }
            lines.append(Lyrics.Line(id: 0, start: start, end: start + dur, text: words.map(\.text).joined().trimmingCharacters(in: .whitespaces), words: words))
        }
        guard !lines.isEmpty else { return nil }
        return finish(lines.sorted { $0.start < $1.start }, timing: lines.contains { !$0.words.isEmpty } ? .word : .line, source: source)
    }

    /// LRCLIB's Lyricsfile (a small YAML document: `lines: - text, start_ms, end_ms, words: - text, start_ms, end_ms`).
    public static func lyricsfile(_ yaml: String, source: String = "LRCLIB") -> Lyrics? {
        var lines: [Lyrics.Line] = []
        var inLines = false
        var current: Lyrics.Line?
        var word: Lyrics.Word?
        func flushWord() { if let w = word { current?.words.append(w); word = nil } }
        func flushLine() { flushWord(); if let l = current { lines.append(l) }; current = nil }
        for raw in yaml.components(separatedBy: .newlines) {
            let indent = raw.prefix { $0 == " " }.count
            var t = raw.trimmingCharacters(in: .whitespaces)
            if indent == 0 && !t.hasPrefix("-") { flushLine(); inLines = t.hasPrefix("lines:"); continue }
            guard inLines, !t.isEmpty else { continue }
            let item = t.hasPrefix("- ")
            if item { t.removeFirst(2) }
            guard let colon = t.firstIndex(of: ":") else { continue }
            let key = String(t[..<colon])
            let value = scalar(String(t[t.index(after: colon)...]))
            let isWord = indent >= 2
            if item && !isWord { flushLine(); current = Lyrics.Line(id: 0, start: 0, end: 0, text: "") }
            if item && isWord { flushWord(); word = Lyrics.Word(text: "", start: 0, end: 0) }
            if isWord && word != nil && (indent >= 4 || item) {
                switch key {
                case "text": word?.text = value
                case "start_ms": word?.start = (Double(value) ?? 0) / 1000
                case "end_ms": word?.end = (Double(value) ?? 0) / 1000
                default: break
                }
            } else {
                switch key {
                case "text": current?.text = value.trimmingCharacters(in: .whitespaces)
                case "start_ms": current?.start = (Double(value) ?? 0) / 1000
                case "end_ms": current?.end = (Double(value) ?? 0) / 1000
                default: break
                }
            }
        }
        flushLine()
        guard !lines.isEmpty else { return nil }
        return finish(lines.sorted { $0.start < $1.start }, timing: lines.contains { !$0.words.isEmpty } ? .word : .line, source: source)
    }

    /// A YAML scalar: double-quoted (with escapes), single-quoted, or plain.
    static func scalar(_ s: String) -> String {
        let v = s.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("\""), v.hasSuffix("\""), v.count >= 2 {
            var out = ""
            var escape = false
            for c in v.dropFirst().dropLast() {
                if escape {
                    switch c { case "n": out.append("\n"); case "t": out.append("\t"); default: out.append(c) }
                    escape = false
                } else if c == "\\" { escape = true } else { out.append(c) }
            }
            return out
        }
        if v.hasPrefix("'"), v.hasSuffix("'"), v.count >= 2 { return String(v.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }
        return v
    }

    private static func time(_ m: NSTextCheckingResult, in s: NSString) -> TimeInterval {
        let min = Double(s.substring(with: m.range(at: 1))) ?? 0
        let sec = Double(s.substring(with: m.range(at: 2))) ?? 0
        var frac = 0.0
        if m.range(at: 3).location != NSNotFound {
            let f = s.substring(with: m.range(at: 3))
            frac = (Double(f) ?? 0) / pow(10, Double(f.count))
        }
        return min * 60 + sec + frac
    }

    /// Numbers the lines and fills each line's end from the next one.
    private static func finish(_ input: [Lyrics.Line], timing: Lyrics.Timing, source: String) -> Lyrics {
        var lines = input
        for i in lines.indices {
            lines[i].id = i
            let next = i + 1 < lines.count ? lines[i + 1].start : lines[i].start + 5
            if lines[i].end <= lines[i].start { lines[i].end = lines[i].words.last?.end ?? next }
            lines[i].end = min(max(lines[i].end, lines[i].words.last?.end ?? 0), max(next, lines[i].start + 0.1))
        }
        return Lyrics(lines: lines, timing: timing, source: source)
    }
}

// MARK: - KRC decryption

public enum KRC {
    static let key: [UInt8] = [0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47, 0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69]

    /// Base64 → skip the 4-byte "krc1" header → XOR with the key → zlib inflate → UTF-8.
    public static func decrypt(base64: String) -> String? {
        guard let data = Data(base64Encoded: base64), data.count > 4 else { return nil }
        var bytes = [UInt8](data.dropFirst(4))
        for i in bytes.indices { bytes[i] ^= key[i % key.count] }
        guard let inflated = zlibInflate(bytes) else { return nil }
        var s = String(decoding: inflated, as: UTF8.self)
        if s.first == "\u{feff}" { s.removeFirst() }
        return s
    }

    static func zlibInflate(_ input: [UInt8]) -> [UInt8]? {
        #if canImport(Compression)
        // The Compression framework's ZLIB is raw deflate: drop the 2-byte zlib header.
        guard input.count > 2 else { return nil }
        let body = Array(input.dropFirst(2))
        var capacity = max(body.count * 8, 64 * 1024)
        while capacity <= 16 * 1024 * 1024 {
            var out = [UInt8](repeating: 0, count: capacity)
            let n = compression_decode_buffer(&out, capacity, body, body.count, nil, COMPRESSION_ZLIB)
            if n > 0 && n < capacity { return Array(out[..<n]) }
            if n == 0 { return nil }
            capacity *= 4
        }
        return nil
        #else
        return nil
        #endif
    }
}

// MARK: - Online sources

/// Free lyrics sources that need no account: LRCLIB (open database, word timing for many songs)
/// and Kugou (word-timed KRC). Both are asked at once; word timing wins, then line timing.
public final class LyricsService: Sendable {
    public struct Query: Sendable, Hashable {
        public var title: String
        public var artist: String
        public var album: String?
        public var duration: TimeInterval?
        public init(title: String, artist: String, album: String? = nil, duration: TimeInterval? = nil) {
            self.title = title; self.artist = artist; self.album = album; self.duration = duration
        }
    }

    let session: URLSession
    let userAgent: String

    public init(userAgent: String = "Pilothouse (https://github.com/yohann69/Pilothouse)") {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        session = URLSession(configuration: c)
        self.userAgent = userAgent
    }

    /// Best lyrics from the online sources (nil when none has them).
    public func fetch(_ q: Query) async -> Lyrics? {
        async let a = lrclib(q)
        async let b = kugou(q)
        let (l, k) = await (a, b)
        return Self.best([l, k].compactMap { $0 })
    }

    public static func best(_ all: [Lyrics]) -> Lyrics? {
        all.first { $0.timing == .word } ?? all.first { $0.timing == .line } ?? all.first
    }

    func get(_ url: URL) async -> Data? {
        var r = URLRequest(url: url)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    // LRCLIB: https://lrclib.net/docs
    public func lrclib(_ q: Query) async -> Lyrics? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [URLQueryItem(name: "track_name", value: q.title), URLQueryItem(name: "artist_name", value: q.artist)]
        if let a = q.album { c.queryItems?.append(URLQueryItem(name: "album_name", value: a)) }
        if let d = q.duration, d > 0 { c.queryItems?.append(URLQueryItem(name: "duration", value: String(Int(d.rounded())))) }
        var json = await get(c.url!).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        if json == nil {
            // No exact match (album or duration differ): search, then keep a result within 3 s.
            var s = URLComponents(string: "https://lrclib.net/api/search")!
            s.queryItems = [URLQueryItem(name: "track_name", value: q.title), URLQueryItem(name: "artist_name", value: q.artist)]
            let results = await get(s.url!).flatMap { try? JSONDecoder().decode([JSONValue].self, from: $0) } ?? []
            json = results.first { r in
                guard let d = q.duration, let rd = r["duration"]?.doubleValue else { return true }
                return abs(d - rd) <= 3
            }
        }
        guard let j = json else { return nil }
        if j["instrumental"]?.boolValue == true { return Lyrics(lines: [], timing: .none, source: "LRCLIB") }
        if j["hasWordSync"]?.boolValue == true, let file = j["lyricsfile"]?.stringValue, let l = LyricsParser.lyricsfile(file) { return l }
        if j["lyricsfile"] == nil, j["hasWordSync"]?.boolValue == true, let id = j["id"]?.intValue,
           let full = await get(URL(string: "https://lrclib.net/api/get/\(id)")!).flatMap({ try? JSONDecoder().decode(JSONValue.self, from: $0) }),
           let file = full["lyricsfile"]?.stringValue, let l = LyricsParser.lyricsfile(file) { return l }
        if let s = j["syncedLyrics"]?.stringValue, let l = LyricsParser.lrc(s, source: "LRCLIB") { return l }
        if let p = j["plainLyrics"]?.stringValue, let l = LyricsParser.lrc(p, source: "LRCLIB") { return l }
        return nil
    }

    // Kugou: candidate search by "artist - title" and duration, then the KRC download.
    public func kugou(_ q: Query) async -> Lyrics? {
        var c = URLComponents(string: "https://lyrics.kugou.com/search")!
        c.queryItems = [URLQueryItem(name: "ver", value: "1"), URLQueryItem(name: "man", value: "yes"), URLQueryItem(name: "client", value: "pc"),
                        URLQueryItem(name: "keyword", value: "\(q.artist) - \(q.title)"), URLQueryItem(name: "hash", value: "")]
        if let d = q.duration, d > 0 { c.queryItems?.append(URLQueryItem(name: "duration", value: String(Int(d * 1000)))) }
        guard let j = await get(c.url!).flatMap({ try? JSONDecoder().decode(JSONValue.self, from: $0) }) else { return nil }
        let candidates = j["candidates"]?.arrayValue ?? []
        func norm(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber } }
        let pick = candidates.first { c in
            let sameSong = norm(c["song"]?.stringValue ?? "").contains(norm(q.title)) || norm(q.title).contains(norm(c["song"]?.stringValue ?? "_"))
            let closeDuration = q.duration.map { d in abs(Double(c["duration"]?.intValue ?? 0) / 1000 - d) <= 3 } ?? true
            return sameSong && closeDuration
        }
        guard let p = pick, let id = p["id"]?.stringValue, let key = p["accesskey"]?.stringValue else { return nil }
        var d = URLComponents(string: "https://lyrics.kugou.com/download")!
        d.queryItems = [URLQueryItem(name: "ver", value: "1"), URLQueryItem(name: "client", value: "pc"), URLQueryItem(name: "id", value: id),
                        URLQueryItem(name: "accesskey", value: key), URLQueryItem(name: "fmt", value: "krc"), URLQueryItem(name: "charset", value: "utf8")]
        guard let dj = await get(d.url!).flatMap({ try? JSONDecoder().decode(JSONValue.self, from: $0) }),
              let content = dj["content"]?.stringValue, let text = KRC.decrypt(base64: content) else { return nil }
        return LyricsParser.krc(text)
    }
}
