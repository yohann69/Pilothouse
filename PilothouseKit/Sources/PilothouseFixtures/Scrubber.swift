import Foundation

/// Free-text scrubbing shared by the anonymizer: known-sensitive strings, URLs, IPs, emails, secrets, home paths.
/// Everything is deterministic for a given input order.
public final class Scrubber: @unchecked Sendable {
    /// Lowercased original → replacement. Matched as whole words, case-insensitively, longest first, in one pass
    /// (so a replacement is never re-replaced).
    private var pairs: [String: String] = [:]
    /// Distinct key lengths (in characters), longest first.
    private var lengths: [Int] = []
    private var dirty = true

    private(set) var ipMap: [String: String] = [:]
    private(set) var hostMap: [String: String] = [:]
    private(set) var hashMap: [String: String] = [:]
    public let seed: UInt64

    /// Hosts whose URLs are public and safe to keep verbatim (artwork, docs, trailers).
    public static let publicHosts: Set<String> = [
        "image.tmdb.org", "www.themoviedb.org", "themoviedb.org", "artworks.thetvdb.com", "thetvdb.com", "www.thetvdb.com",
        "www.imdb.com", "imdb.com", "m.media-amazon.com", "www.youtube.com", "youtube.com", "youtu.be", "github.com",
        "api.github.com", "raw.githubusercontent.com", "wiki.servarr.com", "servarr.com", "radarr.video", "sonarr.tv",
        "prowlarr.com", "trakt.tv", "www.qbittorrent.org", "docs.overseerr.dev", "docs.seerr.dev", "linuxserver.io",
        "www.linuxserver.io", "hotio.dev", "fanart.tv", "assets.fanart.tv", "image.tvmaze.com", "static.tvmaze.com"
    ]

    static let urlRegex = try! NSRegularExpression(pattern: #"(?i)\b(?:https?|udp|wss?)://[^\s"'<>\]\)]+"#)
    static let ipv4Regex = try! NSRegularExpression(pattern: #"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])"#)
    static let ipv6Regex = try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-f:])(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}(?![0-9a-f:])"#)
    static let emailRegex = try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#)
    static let atRegex = try! NSRegularExpression(pattern: #"\S*@\S*"#)
    static let hex32Regex = try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-f])[0-9a-f]{32}(?![0-9a-f])"#)
    static let hex40Regex = try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-f])[0-9a-f]{40}(?![0-9a-f])"#)
    static let hex64Regex = try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])"#)
    static let homeRegex = try! NSRegularExpression(pattern: #"(?i)(/(?:home|Users|mnt/user|volume\d|share|nas)/)([^/\s"]+)"#)
    static let winHomeRegex = try! NSRegularExpression(pattern: #"(?i)([A-Z]:\\+Users\\+)([^\\\s"]+)"#)

    public init(seed: UInt64) { self.seed = seed }

    /// Registers `original` → `replacement` (plus dotted / underscored spellings) for free-text replacement.
    public func add(_ original: String, _ replacement: String, minLength: Int = 4) {
        let o = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard o.count >= minLength, o.lowercased() != replacement.lowercased() else { return }
        insert(o, replacement)
        let plainO = Self.plain(o), plainR = Self.plain(replacement)
        if plainO.count >= minLength {
            insert(plainO, plainR)
            insert(plainO.replacingOccurrences(of: " ", with: "."), plainR.replacingOccurrences(of: " ", with: "."))
            insert(plainO.replacingOccurrences(of: " ", with: "_"), plainR.replacingOccurrences(of: " ", with: "_"))
            insert(plainO.replacingOccurrences(of: " ", with: "-"), plainR.replacingOccurrences(of: " ", with: "-"))
            insert(plainO.replacingOccurrences(of: " ", with: ""), plainR.replacingOccurrences(of: " ", with: ""))
        }
    }

    private func insert(_ o: String, _ r: String) {
        let k = o.lowercased()
        guard k.count >= 3, pairs[k] == nil else { return }
        pairs[k] = r
        dirty = true
    }

    public func knows(_ s: String) -> Bool { pairs[s.lowercased()] != nil }

    /// Alphanumerics and single spaces only ("Dune: Part Two" → "Dune Part Two").
    public static func plain(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive], locale: nil)
        var out = ""
        var lastSpace = true
        for ch in folded {
            if ch.isLetter || ch.isNumber { out.append(ch); lastSpace = false }
            else if ch == "'" || ch == "’" { continue }
            else if !lastSpace { out.append(" "); lastSpace = true }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Stable synthetic replacements

    /// Private addresses become 10.x addresses; public ones land in documentation ranges.
    public func ip(_ original: String) -> String {
        if ["127.0.0.1", "0.0.0.0", "255.255.255.255"].contains(original) { return original }
        if let m = ipMap[original] { return m }
        let n = ipMap.count + 10
        let parts = original.split(separator: ".").compactMap { Int($0) }
        let isPrivate = parts.first == 10 || parts.first == 192 || parts.first == 172 || parts.first == 100
        let r = isPrivate ? "10.0.\(n / 250).\(n % 250 + 2)" : "203.0.113.\(n % 250 + 2)"
        ipMap[original] = r
        return r
    }

    public func ip6(_ original: String) -> String {
        if original == "::1" { return original }
        if let m = ipMap[original] { return m }
        let r = "2001:db8::\(String(ipMap.count + 10, radix: 16))"
        ipMap[original] = r
        return r
    }

    public func host(_ original: String) -> String {
        let h = original.lowercased()
        if Self.publicHosts.contains(h) || h == "localhost" || h.hasSuffix(".invalid") || h.hasSuffix("example.com") { return original }
        if Self.ipv4Regex.firstMatch(in: h, range: NSRange(h.startIndex..., in: h)) != nil { return ip(h) }
        if let m = hostMap[h] { return m }
        let r = "host\(hostMap.count + 1).example.invalid"
        hostMap[h] = r
        return r
    }

    public func setHost(_ original: String, _ replacement: String) { hostMap[original.lowercased()] = replacement }

    /// Info hashes (40 hex) map to stable synthetic hashes, preserving letter case.
    public func hash(_ original: String) -> String {
        let k = original.lowercased()
        let r: String
        if let m = hashMap[k] { r = m } else {
            r = SeededRandom.hash40(seed, hashMap.count + 1)
            hashMap[k] = r
        }
        return original == original.uppercased() && original != original.lowercased() ? r.uppercased() : r
    }

    public func hash64(_ original: String) -> String {
        let k = original.lowercased()
        if let m = hashMap[k] { return m }
        let r = SeededRandom.hash40(seed &+ 7, hashMap.count + 1) + String(SeededRandom.hash40(seed &+ 9, hashMap.count + 1).prefix(24))
        hashMap[k] = r
        return r
    }

    // MARK: Scrubbing

    public func scrub(_ s: String) -> String {
        guard !s.isEmpty else { return s }
        var out = s
        out = replacePairs(out)
        out = replace(Self.urlRegex, in: out) { self.scrubURL($0) }
        out = replace(Self.emailRegex, in: out) { _ in "user.example.invalid" }
        out = replace(Self.atRegex, in: out) { $0.replacingOccurrences(of: "@", with: " at ") }
        out = replace(Self.ipv4Regex, in: out) { m in
            let parts = m.split(separator: ".").compactMap { Int($0) }
            return parts.count == 4 && parts.allSatisfy { $0 <= 255 } ? self.ip(m) : m
        }
        out = replace(Self.ipv6Regex, in: out) { self.ip6($0) }
        out = replace(Self.hex64Regex, in: out) { self.hash64($0) }
        out = replace(Self.hex40Regex, in: out) { self.hash($0) }
        out = replace(Self.hex32Regex, in: out) { _ in "redacted" }
        out = replace(Self.homeRegex, in: out, group: 2) { _ in "user" }
        out = replace(Self.winHomeRegex, in: out, group: 2) { _ in "user" }
        return out
    }

    /// Whole-word, case-insensitive, longest-first replacement of every registered pair in one pass.
    /// Uses a dictionary probe per word start and key length (a regex alternation of thousands of keys is
    /// far too slow on large recordings).
    public func replacePairs(_ s: String) -> String {
        guard !pairs.isEmpty, s.count >= 3 else { return s }
        if dirty {
            lengths = Set(pairs.keys.map(\.count)).sorted(by: >)
            dirty = false
        }
        let orig = Array(s)
        let low = Array(s.lowercased())
        guard orig.count == low.count else { return s } // exotic case mappings: leave as is
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        var out = ""
        var i = 0
        var changed = false
        let n = low.count
        while i < n {
            if i == 0 || !isWord(low[i - 1]) {
                var hit: (Int, String)?
                for l in lengths where i + l <= n {
                    if i + l < n, isWord(low[i + l]) { continue }
                    if let r = pairs[String(low[i..<(i + l)])] { hit = (l, r); break }
                }
                if let (l, r) = hit {
                    out += r; i += l; changed = true
                    continue
                }
            }
            out.append(orig[i]); i += 1
        }
        return changed ? out : s
    }

    /// Keeps public hosts; everything else gets a synthetic host and loses its query and secret-looking path segments.
    public func scrubURL(_ raw: String) -> String {
        guard let comps = URLComponents(string: raw), let h = comps.host, !h.isEmpty else {
            return "https://host.example.invalid/"
        }
        if Self.publicHosts.contains(h.lowercased()) {
            if h.lowercased() == "plex.tv" { return "https://host.example.invalid/" }
            return raw
        }
        var c = URLComponents()
        c.scheme = comps.scheme
        c.host = host(h)
        c.port = comps.port
        let segments = comps.path.split(separator: "/", omittingEmptySubsequences: false).map { seg -> String in
            let s = String(seg)
            if s.count >= 16, s.range(of: #"^[A-Za-z0-9_\-=]+$"#, options: .regularExpression) != nil { return "redacted" }
            return s
        }
        c.path = segments.joined(separator: "/")
        return c.string ?? "https://host.example.invalid/"
    }

    func replace(_ re: NSRegularExpression, in s: String, group: Int = 0, _ f: (String) -> String) -> String {
        let ns = s as NSString
        let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        var last = 0
        for m in matches {
            let r = m.range(at: group)
            guard r.location != NSNotFound else { continue }
            out += ns.substring(with: NSRange(location: last, length: r.location - last))
            out += f(ns.substring(with: r))
            last = r.location + r.length
        }
        out += ns.substring(from: last)
        return out
    }
}
