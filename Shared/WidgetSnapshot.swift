import Foundation

/// What the widgets show. Written by the app, read by the widget extension.
/// Contains display data only (titles, progress, thumbnails) — never addresses, keys or tokens.
struct WidgetSnapshot: Codable, Sendable {
    struct Download: Codable, Sendable, Hashable, Identifiable {
        var id: String
        var name: String
        var progress: Double
        var speed: Int
        var eta: Int?
    }
    struct Title: Codable, Sendable, Hashable, Identifiable {
        var id: String           // library item id (for pilothouse://title/<id>)
        var title: String
        var subtitle: String
        var progress: Double?
        var image: String?       // file name of a thumbnail next to the snapshot
    }
    struct Upcoming: Codable, Sendable, Hashable, Identifiable {
        var id: String
        var title: String
        var subtitle: String     // "S2 · E5 · Title" or "Digital release"
        var date: Date
        var image: String?
    }
    struct Health: Codable, Sendable, Hashable, Identifiable {
        var id: String { service + message }
        var service: String
        var level: String        // ok | warning | error | offline
        var message: String
    }
    var updated: Date = .now
    var downSpeed: Int = 0
    var upSpeed: Int = 0
    var downloads: [Download] = []
    var continueWatching: [Title] = []
    var comingSoon: [Title] = []
    var leaving: [Title] = []
    var upcoming: [Upcoming] = []
    var pendingRequests: Int = 0
    var requests: [Title] = []
    var health: [Health] = []
    var servicesTotal: Int = 0
    var servicesOK: Int = 0

    // Older snapshots on disk lack the newer fields: decode leniently.
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? .now
        downSpeed = try c.decodeIfPresent(Int.self, forKey: .downSpeed) ?? 0
        upSpeed = try c.decodeIfPresent(Int.self, forKey: .upSpeed) ?? 0
        downloads = try c.decodeIfPresent([Download].self, forKey: .downloads) ?? []
        continueWatching = try c.decodeIfPresent([Title].self, forKey: .continueWatching) ?? []
        comingSoon = try c.decodeIfPresent([Title].self, forKey: .comingSoon) ?? []
        leaving = try c.decodeIfPresent([Title].self, forKey: .leaving) ?? []
        upcoming = try c.decodeIfPresent([Upcoming].self, forKey: .upcoming) ?? []
        pendingRequests = try c.decodeIfPresent(Int.self, forKey: .pendingRequests) ?? 0
        requests = try c.decodeIfPresent([Title].self, forKey: .requests) ?? []
        health = try c.decodeIfPresent([Health].self, forKey: .health) ?? []
        servicesTotal = try c.decodeIfPresent(Int.self, forKey: .servicesTotal) ?? 0
        servicesOK = try c.decodeIfPresent(Int.self, forKey: .servicesOK) ?? 0
    }

    static let widgetBundleID = "io.github.yohann69.pilothouse.widgets"
    static let fileName = "widget-snapshot.json"

    /// The app writes here; the sandboxed widget has a read-only exception for exactly this folder
    /// (no App Group needed, so it works with locally signed builds too).
    static let relativePath = "Library/Application Support/Pilothouse/Widget"
    static var directory: URL {
        // Inside the widget's sandbox, the home directory is the container: use the real one.
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appending(path: relativePath)
    }

    static func speed(_ bytes: Int) -> String {
        let b = Double(bytes)
        if b >= 1_000_000 { return String(format: "%.1f MB/s", b / 1_000_000) }
        if b >= 1_000 { return String(format: "%.0f KB/s", b / 1_000) }
        return "\(bytes) B/s"
    }
}
