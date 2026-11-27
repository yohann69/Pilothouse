#if canImport(Vision) && canImport(CoreImage)
import SwiftUI
import Vision
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Lifts the foreground subject (people, creatures, objects) out of artwork with Vision, so it can be
/// layered in front of text or rise out of a card's frame. Results are cached in memory and on disk;
/// artwork without a clear subject is remembered as "none" so the work is never repeated.
public actor SubjectLift {
    public static let shared = SubjectLift()

    private let memory = NSCache<NSString, ImagePipeline.Box>()
    private var none = Set<String>()
    private var inflight: [String: Task<CGImage?, Never>] = [:]
    private let dir = URL.cachesDirectory.appending(path: "pilothouse-subjects")
    private let ci = CIContext(options: [.cacheIntermediates: false])

    private init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        memory.totalCostLimit = 192 * 1024 * 1024
    }

    public func subject(for url: URL, pixelWidth: Int) async -> CGImage? {
        let key = "\(pixelWidth)|\(url.absoluteString)"
        if let hit = memory.object(forKey: key as NSString) { return hit.image }
        if none.contains(key) { return nil }
        if let t = inflight[key] { return await t.value }
        let file = dir.appending(path: Self.fileName(key))
        let task = Task<CGImage?, Never>.detached(priority: .utility) { [ci] in
            if let disk = Self.load(file) { return disk }
            if FileManager.default.fileExists(atPath: file.path() + ".none") { return nil }
            guard let source = await ImagePipeline.shared.image(for: url, pixelWidth: pixelWidth) else { return nil }
            let cut = Self.lift(source, ci: ci)
            if let cut { Self.save(cut, to: file) } else { FileManager.default.createFile(atPath: file.path() + ".none", contents: nil) }
            return cut
        }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        if let result {
            memory.setObject(ImagePipeline.Box(result), forKey: key as NSString, cost: result.bytesPerRow * result.height)
        } else {
            none.insert(key)
        }
        return result
    }

    /// The backdrop with the subject removed and the hole filled from its surroundings (push-pull inpainting:
    /// known pixels are averaged down a pyramid, then pulled back up into the hole), so the background plate
    /// never shows a ghost of the subject. Small on purpose: it's only seen through the hole, softly.
    public func plate(for url: URL, pixelWidth: Int) async -> CGImage? {
        let key = "plate|\(pixelWidth)|\(url.absoluteString)"
        if let hit = memory.object(forKey: key as NSString) { return hit.image }
        let file = dir.appending(path: Self.fileName(key))
        if let disk = Self.load(file) {
            memory.setObject(ImagePipeline.Box(disk), forKey: key as NSString, cost: disk.bytesPerRow * disk.height)
            return disk
        }
        guard let cut = await subject(for: url, pixelWidth: pixelWidth),
              let source = await ImagePipeline.shared.image(for: url, pixelWidth: pixelWidth) else { return nil }
        let result = await Task.detached(priority: .utility) { Self.inpaint(source, subject: cut, width: 480) }.value
        if let result {
            Self.save(result, to: file)
            memory.setObject(ImagePipeline.Box(result), forKey: key as NSString, cost: result.bytesPerRow * result.height)
        }
        return result
    }

    nonisolated static func inpaint(_ image: CGImage, subject: CGImage, width: Int) -> CGImage? {
        let w = width, h = max(1, Int(Double(width) * Double(image.height) / Double(image.width)))
        func rgba(_ img: CGImage) -> [UInt8]? {
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return buf
        }
        guard let px = rgba(image), let sub = rgba(subject) else { return nil }
        // Unknown = subject, grown by a few pixels so its outline goes too.
        var known = [Float](repeating: 1, count: w * h)
        let grow = max(2, w / 80)
        for y in 0..<h { for x in 0..<w where sub[(y * w + x) * 4 + 3] > 12 {
            for dy in -grow...grow { for dx in -grow...grow {
                let xx = x + dx, yy = y + dy
                if xx >= 0, yy >= 0, xx < w, yy < h { known[yy * w + xx] = 0 }
            } }
        } }
        // Level 0 premultiplied by "known".
        var levels: [(w: Int, h: Int, c: [Float], k: [Float])] = []
        var c0 = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { for ch in 0..<3 { c0[i * 3 + ch] = Float(px[i * 4 + ch]) * known[i] } }
        levels.append((w, h, c0, known))
        // Push: average down until a level is fully known (or tiny).
        while let last = levels.last, last.w > 2, last.h > 2, last.k.contains(where: { $0 < 0.999 }) {
            let nw = (last.w + 1) / 2, nh = (last.h + 1) / 2
            var c = [Float](repeating: 0, count: nw * nh * 3), k = [Float](repeating: 0, count: nw * nh)
            for y in 0..<last.h { for x in 0..<last.w {
                let i = y * last.w + x, j = (y / 2) * nw + x / 2
                k[j] += last.k[i]
                for ch in 0..<3 { c[j * 3 + ch] += last.c[i * 3 + ch] }
            } }
            // Normalize to "average of known", keep weight in 0…1.
            for j in 0..<(nw * nh) where k[j] > 0 {
                for ch in 0..<3 { c[j * 3 + ch] /= k[j] }
                k[j] = min(1, k[j])
                for ch in 0..<3 { c[j * 3 + ch] *= k[j] }
            }
            levels.append((nw, nh, c, k))
        }
        // Pull: fill each level's unknown part from the coarser one.
        for l in stride(from: levels.count - 2, through: 0, by: -1) {
            let coarse = levels[l + 1]
            var fine = levels[l]
            for y in 0..<fine.h { for x in 0..<fine.w {
                let i = y * fine.w + x, j = min(coarse.h - 1, y / 2) * coarse.w + min(coarse.w - 1, x / 2)
                let kc = coarse.k[j] > 0 ? 1 / coarse.k[j] : 0
                let a = fine.k[i]
                for ch in 0..<3 {
                    let up = coarse.c[j * 3 + ch] * kc
                    fine.c[i * 3 + ch] = fine.c[i * 3 + ch] + (1 - a) * up
                }
                fine.k[i] = 1
            } }
            levels[l] = fine
        }
        let out = levels[0]
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) { for ch in 0..<3 { bytes[i * 4 + ch] = UInt8(max(0, min(255, out.c[i * 3 + ch]))) } }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Full-frame image where everything but the subject is transparent (same size as the source),
    /// so it can be stacked exactly on top of the original. Nil when no subject covers a useful area.
    nonisolated static func lift(_ image: CGImage, ci: CIContext) -> CGImage? {
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([request])) != nil, let obs = request.results?.first, !obs.allInstances.isEmpty,
              let buffer = try? obs.generateMaskedImage(ofInstances: obs.allInstances, from: handler, croppedToInstancesExtent: false)
        else { return nil }
        let masked = CIImage(cvPixelBuffer: buffer)
        guard let out = ci.createCGImage(masked, from: masked.extent) else { return nil }
        // Ignore "subjects" that are tiny specks or the whole frame (nothing to lift).
        if let mask = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) {
            let coverage = Self.coverage(mask)
            if coverage < 0.04 || coverage > 0.85 { return nil }
        }
        return out
    }

    private nonisolated static func coverage(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        var on = 0, total = 0
        let step = max(1, min(w, h) / 64)
        for y in stride(from: 0, to: h, by: step) {
            let p = base.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
            for x in stride(from: 0, to: w, by: step) { total += 1; if p[x] > 0.5 { on += 1 } }
        }
        return total == 0 ? 0 : Double(on) / Double(total)
    }

    private nonisolated static func fileName(_ key: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return String(h, radix: 16) + ".png"
    }

    private nonisolated static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private nonisolated static func save(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

/// The artwork with its subject removed and the hole filled (see `SubjectLift.plate`).
public struct PlateImage: View {
    let urls: [URL]
    var pixelWidth: Int
    @State private var image: CGImage?
    public init(_ urls: [URL?], pixelWidth: Int = 1600) { self.urls = urls.compactMap { $0 }; self.pixelWidth = pixelWidth }
    public var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill).transition(.opacity)
            }
        }
        .task(id: urls.first) {
            image = nil
            guard let url = urls.first else { return }
            let plate = await SubjectLift.shared.plate(for: url, pixelWidth: pixelWidth)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { image = plate }
        }
    }
}

/// The lifted subject of some artwork, drawn with the same geometry as the artwork itself.
public struct SubjectImage: View {
    let urls: [URL]
    var pixelWidth: Int
    var contentMode: ContentMode
    var onLoaded: (Bool) -> Void
    @State private var image: CGImage?

    public init(_ urls: [URL?], pixelWidth: Int = 1280, contentMode: ContentMode = .fill, onLoaded: @escaping (Bool) -> Void = { _ in }) {
        self.urls = urls.compactMap { $0 }
        self.pixelWidth = pixelWidth
        self.contentMode = contentMode
        self.onLoaded = onLoaded
    }

    public var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .task(id: urls.first) {
            image = nil
            guard let url = urls.first else { onLoaded(false); return }
            let cut = await SubjectLift.shared.subject(for: url, pixelWidth: pixelWidth)
            guard !Task.isCancelled else { return }     // the artwork changed while Vision was working
            withAnimation(.easeOut(duration: 0.6)) { image = cut }
            onLoaded(cut != nil)
        }
    }
}
#endif
