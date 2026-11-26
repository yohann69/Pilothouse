import Foundation

/// Test downloads that never touch the internet: a private multi-file torrent whose only tracker
/// is a closed local port, a magnet for a random info-hash, and an NZB for a fake article.
enum DLFixtures {
    struct Torrent {
        var name: String
        var data: Data
        /// Upper-case hex info-hash.
        var infoHash: String
        var totalSize: Int64
        var files: [String]
    }

    /// Builds a two-file torrent (`a.bin` 40 KiB, `b.bin` 24 KiB) with random content.
    static func torrent(name: String = "pilothouse-ci-\(UUID().uuidString.prefix(8).lowercased())") -> Torrent {
        let pieceLength = 16_384
        var gen = SystemRandomNumberGenerator()
        let a = Data((0..<40_960).map { _ in UInt8.random(in: 0...255, using: &gen) })
        let b = Data((0..<24_576).map { _ in UInt8.random(in: 0...255, using: &gen) })
        let all = a + b
        var pieces = Data()
        var offset = 0
        while offset < all.count {
            let end = min(offset + pieceLength, all.count)
            pieces += SHA1.hash(all.subdata(in: offset..<end))
            offset = end
        }
        let info: Bencode = .dict([
            ("files", .list([
                .dict([("length", .int(Int64(a.count))), ("path", .list([.string("a.bin")]))]),
                .dict([("length", .int(Int64(b.count))), ("path", .list([.string("b.bin")]))])
            ])),
            ("name", .string(name)),
            ("piece length", .int(Int64(pieceLength))),
            ("pieces", .bytes(pieces)),
            ("private", .int(1))
        ])
        let infoData = info.encoded
        let torrent: Bencode = .dict([
            ("announce", .string("http://127.0.0.1:1/announce")),
            ("created by", .string("Pilothouse tests")),
            ("info", .raw(infoData))
        ])
        return Torrent(name: name, data: torrent.encoded, infoHash: SHA1.hex(SHA1.hash(infoData)).uppercased(),
                       totalSize: Int64(all.count), files: ["a.bin", "b.bin"])
    }

    /// A magnet for a random info-hash with a dead local tracker (stays at "fetching metadata").
    static func magnet() -> (uri: String, infoHash: String, name: String) {
        let hash = SHA1.hex(SHA1.hash(Data(UUID().uuidString.utf8))).uppercased()
        let name = "pilothouse-ci-magnet-\(hash.prefix(6).lowercased())"
        return ("magnet:?xt=urn:btih:\(hash)&dn=\(name)&tr=http%3A%2F%2F127.0.0.1%3A1%2Fannounce", hash, name)
    }

    /// One-file NZB pointing at an article that doesn't exist.
    static func nzb(name: String) -> Data {
        let id = UUID().uuidString.lowercased()
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE nzb PUBLIC "-//newzBin//DTD NZB 1.1//EN" "http://www.newzbin.com/DTD/nzb/nzb-1.1.dtd">
        <nzb xmlns="http://www.newzbin.com/DTD/2003/nzb">
         <head><meta type="title">\(name)</meta></head>
         <file poster="ci@example.invalid" date="1700000000" subject="\(name) [1/2] - &quot;\(name).part1.bin&quot; yEnc (1/1)">
          <groups><group>alt.binaries.test</group></groups>
          <segments><segment bytes="512000" number="1">\(id)-1@example.invalid</segment></segments>
         </file>
         <file poster="ci@example.invalid" date="1700000000" subject="\(name) [2/2] - &quot;\(name).part2.bin&quot; yEnc (1/1)">
          <groups><group>alt.binaries.test</group></groups>
          <segments><segment bytes="256000" number="1">\(id)-2@example.invalid</segment></segments>
         </file>
        </nzb>
        """.utf8)
    }
}

/// Minimal bencoding (dictionary keys are given in sorted order by the caller).
indirect enum Bencode {
    case int(Int64)
    case string(String)
    case bytes(Data)
    case list([Bencode])
    case dict([(String, Bencode)])
    case raw(Data)

    var encoded: Data {
        switch self {
        case .int(let i): return Data("i\(i)e".utf8)
        case .string(let s): return Bencode.bytes(Data(s.utf8)).encoded
        case .bytes(let d): return Data("\(d.count):".utf8) + d
        case .list(let l): return Data("l".utf8) + l.reduce(Data()) { $0 + $1.encoded } + Data("e".utf8)
        case .dict(let d):
            return Data("d".utf8) + d.reduce(Data()) { $0 + Bencode.string($1.0).encoded + $1.1.encoded } + Data("e".utf8)
        case .raw(let d): return d
        }
    }
}

/// Pure-Swift SHA-1 (CryptoKit isn't available on Linux); only used to build test torrents.
enum SHA1 {
    static func hash(_ data: Data) -> Data {
        var h0: UInt32 = 0x67452301, h1: UInt32 = 0xEFCDAB89, h2: UInt32 = 0x98BADCFE, h3: UInt32 = 0x10325476, h4: UInt32 = 0xC3D2E1F0
        var msg = [UInt8](data)
        let bitLength = UInt64(msg.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in (0..<8).reversed() { msg.append(UInt8((bitLength >> (UInt64(i) * 8)) & 0xFF)) }
        var w = [UInt32](repeating: 0, count: 80)
        for chunk in stride(from: 0, to: msg.count, by: 64) {
            for i in 0..<16 {
                let j = chunk + i * 4
                w[i] = UInt32(msg[j]) << 24 | UInt32(msg[j + 1]) << 16 | UInt32(msg[j + 2]) << 8 | UInt32(msg[j + 3])
            }
            for i in 16..<80 {
                let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
                w[i] = x << 1 | x >> 31
            }
            var a = h0, b = h1, c = h2, d = h3, e = h4
            for i in 0..<80 {
                let (f, k): (UInt32, UInt32) = switch i {
                case 0..<20: ((b & c) | (~b & d), 0x5A827999)
                case 20..<40: (b ^ c ^ d, 0x6ED9EBA1)
                case 40..<60: ((b & c) | (b & d) | (c & d), 0x8F1BBCDC)
                default: (b ^ c ^ d, 0xCA62C1D6)
                }
                let temp = (a << 5 | a >> 27) &+ f &+ e &+ k &+ w[i]
                e = d; d = c; c = b << 30 | b >> 2; b = a; a = temp
            }
            h0 = h0 &+ a; h1 = h1 &+ b; h2 = h2 &+ c; h3 = h3 &+ d; h4 = h4 &+ e
        }
        var out = Data()
        for h in [h0, h1, h2, h3, h4] { for s in [24, 16, 8, 0] { out.append(UInt8((h >> UInt32(s)) & 0xFF)) } }
        return out
    }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
}
