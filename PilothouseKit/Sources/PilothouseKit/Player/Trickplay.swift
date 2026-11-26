import Foundation

/// Plex BIF ("Base Index Frames") trickplay archive: JPEG thumbnails at a fixed interval.
/// Layout: 8-byte magic, UInt32 version, UInt32 count, UInt32 interval (ms), reserved to 64,
/// then (timestamp, offset) UInt32 pairs terminated by 0xFFFFFFFF, then JPEG data.
public struct BIFArchive: Sendable {
    public let interval: TimeInterval
    private let data: Data
    private let entries: [(time: UInt32, offset: UInt32)]

    static let magic: [UInt8] = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]

    public init?(data: Data) {
        guard data.count > 64, Array(data.prefix(8)) == Self.magic else { return nil }
        let bytes = [UInt8](data)
        func u32(_ o: Int) -> UInt32 {
            let b0 = UInt32(bytes[o])
            let b1 = UInt32(bytes[o + 1]) << 8
            let b2 = UInt32(bytes[o + 2]) << 16
            let b3 = UInt32(bytes[o + 3]) << 24
            return b0 | b1 | b2 | b3
        }
        let count = Int(u32(12))
        var ms = u32(16)
        if ms == 0 { ms = 1000 }
        var list: [(UInt32, UInt32)] = []
        list.reserveCapacity(count + 1)
        var o = 64
        while o + 8 <= data.count {
            let t = u32(o), off = u32(o + 4)
            list.append((t, off))
            if t == 0xFFFFFFFF { break }
            o += 8
        }
        guard list.count >= 2 else { return nil }
        interval = TimeInterval(ms) / 1000
        self.data = data
        entries = list
    }

    public var count: Int { max(0, entries.count - 1) }

    /// JPEG data for the thumbnail nearest to `time`.
    public func image(at time: TimeInterval) -> Data? {
        guard count > 0 else { return nil }
        let i = min(count - 1, max(0, Int(time / interval)))
        let start = Int(entries[i].offset), end = Int(entries[i + 1].offset)
        guard start >= 0, end <= data.count, end > start else { return nil }
        return data.subdata(in: start..<end)
    }

    /// Build an archive (used by tests and fixtures).
    public static func make(images: [Data], intervalMS: UInt32) -> Data {
        var d = Data(magic)
        func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(0); put(UInt32(images.count)); put(intervalMS)
        d.append(Data(count: 64 - d.count))
        var offset = UInt32(64 + (images.count + 1) * 8)
        for (i, img) in images.enumerated() { put(UInt32(i)); put(offset); offset += UInt32(img.count) }
        put(0xFFFFFFFF); put(offset)
        for img in images { d.append(img) }
        return d
    }
}
