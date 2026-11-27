import Foundation
import WidgetKit
import AppKit
import PilothouseKit
import PilothouseUI

/// Writes the widgets' snapshot (display data only) and asks WidgetKit to refresh, at most every 30 s.
@MainActor
enum WidgetPublisher {
    private static var last = Date.distantPast
    private static var lastSignature = 0
    private static var loop: Task<Void, Never>?

    static func start() {
        loop?.cancel()
        loop = Task {
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                await publish()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    static func publish() async {
        let app = AppModel.shared
        var s = WidgetSnapshot()
        if let t = app.torrents {
            s.downSpeed = t.server.dlSpeed
            s.upSpeed = t.server.upSpeed
            s.downloads = t.downloading.sorted { $0.dlspeed > $1.dlspeed }.prefix(8).map {
                .init(id: $0.hash, name: NotificationHub.libraryMatch(forRelease: $0.name)?.title ?? $0.name,
                      progress: $0.progress, speed: $0.dlspeed, eta: $0.eta < 8_640_000 ? $0.eta : nil)
            }
        }
        let dir = WidgetSnapshot.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Continue watching (media servers) — matched to library items when possible so taps open the right page.
        let library = CinemaCatalog.movies(app) + CinemaCatalog.shows(app)
        for server in app.allMediaServers {
            for hub in server.hubs where hub.style == .continueWatching {
                for i in hub.items.prefix(5) {
                    let name = i.grandparentTitle ?? i.title
                    let match = library.first { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }
                    let left = (i.duration ?? 0) - (i.resumePosition ?? 0)
                    let sub = i.kind == .episode ? "S\(i.parentIndex ?? 0) · E\(i.index ?? 0) · \(i.title)"
                        : left > 60 ? "\(Int(left / 60)) min left" : "Continue"
                    let img = await thumbnail(server.backdrop(i, width: 600).compactMap { $0 }.first, name: "cw-\(i.id)")
                    s.continueWatching.append(.init(id: match?.id ?? "", title: name, subtitle: sub, progress: i.progress, image: img))
                }
            }
        }
        // Leaving soon (Maintainerr), one per title.
        var seen = Set<String>()
        for l in MaintainerrHub.shared.leaving where (l.media.daysLeft ?? 99) <= 14 && seen.insert(l.media.title).inserted {
            let match = library.first { ($0.tmdbID != nil && $0.tmdbID == l.media.tmdbID) || ($0.tvdbID != nil && $0.tvdbID == l.media.tvdbID) }
            let img = await thumbnail((match?.backdrops.compactMap { $0 }.first) ?? l.media.posterURL, name: "lv-\(l.media.id)")
            s.leaving.append(.init(id: match?.id ?? "", title: l.media.title, subtitle: l.media.countdown, progress: nil, image: img))
            if s.leaving.count >= 5 { break }
        }
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(s) else { return }
        let signature = data.hashValue
        guard signature != lastSignature || Date().timeIntervalSince(last) > 300 else { return }
        lastSignature = signature
        last = .now
        try? data.write(to: dir.appending(path: WidgetSnapshot.fileName), options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Small JPEG next to the snapshot (the widget can't fetch from your servers itself).
    private static func thumbnail(_ url: URL?, name: String) async -> String? {
        guard let url else { return nil }
        let file = WidgetSnapshot.directory.appending(path: name + ".jpg")
        if FileManager.default.fileExists(atPath: file.path()) { return file.lastPathComponent }
        guard let cg = await ImagePipeline.shared.image(for: url, pixelWidth: 600) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else { return nil }
        try? jpg.write(to: file)
        return file.lastPathComponent
    }
}
