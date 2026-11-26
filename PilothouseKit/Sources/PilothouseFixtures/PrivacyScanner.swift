import Foundation

/// Scans a fixtures tree for anything that must never be committed: LAN addresses, API keys, e-mail
/// addresses, personal names and the denylist kept next to the datasets.
public enum PrivacyScanner {
    public struct Finding: Sendable, CustomStringConvertible {
        public var file: String
        public var rule: String
        public var excerpt: String
        public var description: String { "\(file): \(rule) → \(excerpt)" }
    }

    /// Literal (case-insensitive) strings that fail the scan anywhere in the tree.
    public static let bannedLiterals = ["192.168.", "Yohann", "passmail", "plex.tv/users"]

    static let hex32 = try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-f])[0-9a-f]{32}(?![0-9a-f])"#)

    /// Name of the optional denylist file at the fixtures root: one SHA-256 (hex) of a lowercased banned
    /// string per line. Hashes let the tree list the real torrent / indexer names of a recording without
    /// committing them in clear.
    public static let denylistFile = "privacy-denylist.sha256"

    /// Files the scan reads (documentation is exempt from the `@` rule, never from the others).
    static func files(under root: URL) -> [URL] {
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        var out: [URL] = []
        while let u = e?.nextObject() as? URL {
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, u.lastPathComponent != denylistFile {
                out.append(u)
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// Runs every rule. `extra` are additional banned literals (for example the real names of a recording,
    /// passed in by the maintainer's local run and never committed).
    public static func scan(root inRoot: URL, extra: [String] = []) -> [Finding] {
        let root = inRoot.resolvingSymlinksInPath()
        var findings: [Finding] = []
        let denyHashes = loadDenylist(root)
        let literals = bannedLiterals + extra.filter { $0.count >= 4 }
        var tokenFiles: [String: [String]] = [:]
        for url in files(under: root) {
            guard let data = try? Data(contentsOf: url) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            let rel = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let lower = text.lowercased()
            for l in literals where lower.contains(l.lowercased()) {
                findings.append(Finding(file: rel, rule: "banned literal", excerpt: excerpt(text, l)))
            }
            let isDoc = url.pathExtension.lowercased() == "md"
            if !isDoc, let i = text.firstIndex(of: "@") {
                findings.append(Finding(file: rel, rule: "'@' (e-mail or user handle)", excerpt: around(text, i)))
            }
            let ns = text as NSString
            if let m = hex32.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                findings.append(Finding(file: rel, rule: "32-hex API key", excerpt: ns.substring(with: m.range)))
            }
            if !denyHashes.isEmpty {
                for token in candidateTokens(lower) { tokenFiles[token, default: []].append(rel) }
            }
        }
        for (token, files) in tokenFiles where denyHashes.contains(SHA256.hex(token)) {
            for f in Set(files).sorted() {
                findings.append(Finding(file: f, rule: "denylisted name (hash match)", excerpt: String(token.prefix(3)) + "…"))
            }
        }
        return findings
    }

    static func loadDenylist(_ root: URL) -> Set<String> {
        guard let s = try? String(contentsOf: root.appendingPathComponent(denylistFile), encoding: .utf8) else { return [] }
        return Set(s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { $0.count == 64 })
    }

    /// Every JSON string value and every 1…6-word window of alphanumeric words, lowercased. Denylisted
    /// names are hashed in the same normalized forms (see `denylistEntry`).
    static func candidateTokens(_ lower: String) -> Set<String> {
        var out = Set<String>()
        func add(_ v: String) {
            guard v.count >= 4 && v.count <= 300 else { return }
            out.insert(v)
            out.insert(v.split { !($0.isLetter || $0.isNumber) }.joined(separator: " "))
        }
        // Whole quoted strings, plus their path segments with and without a file extension.
        var inString = false, escaped = false, cur = ""
        for ch in lower {
            if inString {
                if escaped { escaped = false; cur.append(ch); continue }
                if ch == "\\" { escaped = true; continue }
                if ch == "\"" {
                    inString = false
                    add(cur)
                    if cur.contains("/") {
                        for seg in cur.split(separator: "/") {
                            let s = String(seg)
                            add(s)
                            if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) <= 5 { add(String(s[..<dot])) }
                        }
                    }
                    cur = ""; continue
                }
                cur.append(ch)
            } else if ch == "\"" { inString = true }
        }
        return out
    }

    /// Hash forms of a banned name: the lowercased string and its plain word form.
    public static func denylistEntries(_ name: String) -> [String] {
        let l = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = l.split { !($0.isLetter || $0.isNumber) }.joined(separator: " ")
        return Array(Set([l, words].filter { $0.count >= 4 }.map(SHA256.hex)))
    }

    static func excerpt(_ text: String, _ needle: String) -> String {
        guard let r = text.range(of: needle, options: .caseInsensitive) else { return needle }
        return around(text, r.lowerBound)
    }

    static func around(_ text: String, _ i: String.Index) -> String {
        let start = text.index(i, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(i, offsetBy: 20, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
    }
}

/// Small portable SHA-256 (CryptoKit is unavailable on Linux).
public enum SHA256 {
    static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    public static func hex(_ s: String) -> String {
        let hex: [Character] = Array("0123456789abcdef")
        var out = ""
        out.reserveCapacity(64)
        for b in digest(Array(s.utf8)) { out.append(hex[Int(b >> 4)]); out.append(hex[Int(b & 0xf)]) }
        return out
    }

    public static func digest(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var m = message
        let bitLength = UInt64(message.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in (0..<8).reversed() { m.append(UInt8((bitLength >> (UInt64(i) * 8)) & 0xff)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: m.count, by: 64) {
            for i in 0..<16 {
                w[i] = UInt32(m[chunk + i * 4]) << 24 | UInt32(m[chunk + i * 4 + 1]) << 16 | UInt32(m[chunk + i * 4 + 2]) << 8 | UInt32(m[chunk + i * 4 + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }
        return h.flatMap { v in (0..<4).reversed().map { UInt8((v >> (UInt32($0) * 8)) & 0xff) } }
    }
}
