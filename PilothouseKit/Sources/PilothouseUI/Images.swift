import SwiftUI
import ImageIO

/// Memory + disk cached, downsampled image loading. Decoding happens off the main thread,
/// requests for the same URL are coalesced, and each image's dominant colour is remembered
/// so later placeholders (and title-page tints) can use it before the image arrives.
public final class ImagePipeline: @unchecked Sendable {
    public static let shared = ImagePipeline()

    private let memory: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.totalCostLimit = 256 * 1024 * 1024
        return c
    }()
    private let colors = NSCache<NSString, ColorBox>()
    private let session: URLSession
    private let inflight = InflightRegistry()

    final class Box: @unchecked Sendable {
        let image: CGImage
        init(_ i: CGImage) { image = i }
    }
    final class ColorBox: @unchecked Sendable {
        let palette: ArtworkPalette
        init(_ p: ArtworkPalette) { palette = p }
    }

    private init() {
        let cfg = URLSessionConfiguration.default
        let dir = URL.cachesDirectory.appending(path: "pilothouse-images")
        cfg.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 1024 * 1024 * 1024, directory: dir)
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.timeoutIntervalForRequest = 20
        session = URLSession(configuration: cfg)
    }

    public static var cacheDirectory: URL { URL.cachesDirectory.appending(path: "pilothouse-images") }

    public func cached(_ url: URL, pixelWidth: Int) -> CGImage? {
        memory.object(forKey: key(url, pixelWidth))?.image
    }

    /// Palette of an image loaded before (any size).
    public func palette(for url: URL) -> ArtworkPalette? {
        colors.object(forKey: url.absoluteString as NSString)?.palette
    }

    private func key(_ url: URL, _ w: Int) -> NSString { "\(w)|\(url.absoluteString)" as NSString }

    public func image(for url: URL, pixelWidth: Int) async -> CGImage? {
        let k = key(url, pixelWidth)
        if let hit = memory.object(forKey: k) { return hit.image }
        let task = await inflight.task(for: k as String) { [session] in
            do {
                var req = URLRequest(url: url)
                req.cachePolicy = .returnCacheDataElseLoad
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
                return Self.downsample(data, maxPixel: pixelWidth).map(Box.init)
            } catch { return nil }
        }
        let result = await task.value
        await inflight.finish(k as String)
        if let result {
            memory.setObject(result, forKey: k, cost: result.image.bytesPerRow * result.image.height)
            let ck = url.absoluteString as NSString
            if colors.object(forKey: ck) == nil, let p = ArtworkPalette(image: result.image) {
                colors.setObject(ColorBox(p), forKey: ck)
            }
        }
        return result?.image
    }

    public func clear() {
        memory.removeAllObjects()
        colors.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    static func downsample(_ data: Data, maxPixel: Int) -> CGImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return nil }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel)
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts)
    }

    actor InflightRegistry {
        private var tasks: [String: Task<Box?, Never>] = [:]
        func task(for key: String, _ make: @escaping @Sendable () async -> Box?) -> Task<Box?, Never> {
            if let t = tasks[key] { return t }
            let t = Task { await make() }
            tasks[key] = t
            return t
        }
        func finish(_ key: String) { tasks[key] = nil }
    }
}

/// Colours extracted from artwork, contrast-checked for use as tints.
public struct ArtworkPalette: Sendable, Hashable {
    public var dominant: Color
    public var vibrant: Color
    /// Relative luminance of the dominant colour (0…1).
    public var luminance: Double

    /// Whether white text is legible on the dominant colour.
    public var prefersLightText: Bool { luminance < 0.5 }

    init?(image: CGImage) {
        // Average a 12×12 downscale; pick the most saturated cell as the vibrant colour.
        let side = 12
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var r = 0.0, g = 0.0, b = 0.0
        var best = (sat: -1.0, r: 0.0, g: 0.0, b: 0.0)
        for i in 0..<(side * side) {
            let pr = Double(px[i * 4]) / 255, pg = Double(px[i * 4 + 1]) / 255, pb = Double(px[i * 4 + 2]) / 255
            r += pr; g += pg; b += pb
            let mx = max(pr, pg, pb), mn = min(pr, pg, pb)
            let sat = mx == 0 ? 0 : (mx - mn) / mx
            let score = sat * (0.35 + mx)   // prefer saturated and not too dark
            if score > best.sat { best = (score, pr, pg, pb) }
        }
        let n = Double(side * side)
        r /= n; g /= n; b /= n
        dominant = Color(.sRGB, red: r, green: g, blue: b)
        vibrant = Color(.sRGB, red: best.r, green: best.g, blue: best.b)
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        luminance = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public init(dominant: Color, vibrant: Color, luminance: Double) {
        self.dominant = dominant; self.vibrant = vibrant; self.luminance = luminance
    }
}

/// Async image backed by `ImagePipeline`. Tries each candidate URL in order, shows the
/// artwork's remembered colour (or a shimmering skeleton) until loaded, then cross-fades in.
public struct RemoteImage<Placeholder: View>: View {
    let urls: [URL]
    var contentMode: ContentMode
    var pixelWidth: Int
    @ViewBuilder var placeholder: () -> Placeholder
    var onPalette: ((ArtworkPalette) -> Void)?

    @State private var image: CGImage?
    @State private var loadedKey: String?
    @State private var failed = false

    public init(_ urls: [URL?], contentMode: ContentMode = .fill, pixelWidth: Int = 400,
                onPalette: ((ArtworkPalette) -> Void)? = nil,
                @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.urls = urls.compactMap { $0 }
        self.contentMode = contentMode
        self.pixelWidth = pixelWidth
        self.placeholder = placeholder
        self.onPalette = onPalette
    }

    private var key: String { urls.map(\.absoluteString).joined(separator: "|") + "@\(pixelWidth)" }

    public var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: key) {
            if loadedKey == key, image != nil { return }
            if let first = urls.first, let hit = ImagePipeline.shared.cached(first, pixelWidth: pixelWidth) {
                image = hit; loadedKey = key
                if let p = ImagePipeline.shared.palette(for: first) { onPalette?(p) }
                return
            }
            image = nil
            for url in urls {
                if Task.isCancelled { return }
                if let img = await ImagePipeline.shared.image(for: url, pixelWidth: pixelWidth) {
                    withAnimation(Motion.reveal) { image = img }
                    loadedKey = key
                    if let p = ImagePipeline.shared.palette(for: url) { onPalette?(p) }
                    return
                }
            }
            failed = true
        }
    }
}

public extension RemoteImage where Placeholder == PosterPlaceholder {
    init(_ urls: [URL?], contentMode: ContentMode = .fill, pixelWidth: Int = 400, symbol: String = "photo",
         title: String? = nil, onPalette: ((ArtworkPalette) -> Void)? = nil) {
        let known = urls.compactMap { $0 }.first.flatMap { ImagePipeline.shared.palette(for: $0) }
        self.init(urls, contentMode: contentMode, pixelWidth: pixelWidth, onPalette: onPalette) {
            PosterPlaceholder(symbol: symbol, title: title, palette: known)
        }
    }
}

/// Placeholder: the artwork's remembered colour, else a shimmering skeleton. When a title is
/// given and no image exists, it renders a designed generated poster instead of a grey box.
public struct PosterPlaceholder: View {
    var symbol: String
    var title: String?
    var palette: ArtworkPalette?

    public init(symbol: String = "photo", title: String? = nil, palette: ArtworkPalette? = nil) {
        self.symbol = symbol; self.title = title; self.palette = palette
    }

    public var body: some View {
        if let palette {
            Rectangle().fill(palette.dominant.gradient)
        } else if let title {
            GeneratedArtwork(title: title, symbol: symbol)
        } else {
            Rectangle().fill(.quaternary).shimmering()
                .overlay { Image(systemName: symbol).font(.title2).foregroundStyle(.tertiary) }
        }
    }
}

/// Designed stand-in for missing artwork: the title typeset on a deterministic gradient.
public struct GeneratedArtwork: View {
    var title: String
    var symbol: String

    public init(title: String, symbol: String = "film") { self.title = title; self.symbol = symbol }

    private var colors: [Color] {
        // Deterministic hue from the title (stable across launches).
        var h: UInt64 = 1469598103934665603
        for b in title.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let hue = Double(h % 360) / 360
        return [Color(hue: hue, saturation: 0.55, brightness: 0.55), Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.28)]
    }

    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: symbol)
                .font(.system(size: 54, weight: .thin))
                .foregroundStyle(.white.opacity(0.18))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(12)
            Text(title)
                .font(.system(size: 17, weight: .bold, design: .default))
                .foregroundStyle(.white)
                .lineLimit(4)
                .minimumScaleFactor(0.6)
                .padding(12)
        }
    }
}
