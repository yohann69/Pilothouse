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
    var updated: Date = .now
    var downSpeed: Int = 0
    var upSpeed: Int = 0
    var downloads: [Download] = []
    var continueWatching: [Title] = []
    var comingSoon: [Title] = []
    var leaving: [Title] = []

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
