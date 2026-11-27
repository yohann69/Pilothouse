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
