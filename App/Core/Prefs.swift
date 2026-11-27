import SwiftUI
import PilothouseKit
import PilothouseUI

/// User-customizable preferences (AppStorage keys).
enum Prefs {
    static let torrentInterval = "torrentRefreshInterval"
    static let backgroundInterval = "backgroundRefreshInterval"
    static let posterSize = "posterSize"
    static let movieLayout = "movieLayout"
    static let seriesLayout = "seriesLayout"
    static let movieSort = "movieSort"
    static let movieSortAsc = "movieSortAscending"
    static let movieFilter = "movieFilter"
    static let seriesSort = "seriesSort"
    static let seriesSortAsc = "seriesSortAscending"
    static let seriesFilter = "seriesFilter"
    static let torrentFilter = "torrentFilter"
    static let notifyTorrentComplete = "notifyTorrentComplete"
    static let notifyArrImports = "notifyArrImports"
    static let showMenuBar = "showMenuBarExtra"
    static let menuBarShowsSpeed = "menuBarShowsSpeed"
    static let sidebarHidden = "sidebarHiddenSections"
    static let sidebarOrder = "sidebarOrder"
    static let dashboardCards = "dashboardCards"
    static let dashboardHidden = "dashboardHiddenCards"
    static let calendarDays = "calendarDays"
    static let confirmDestructive = "confirmDestructive"
    static let preferLocalImages = "preferLocalImages"
    static let showUnmonitoredCalendar = "showUnmonitoredCalendar"
    static let seerrDefault4K = "seerrDefault4K"
    static let tintedGlass = "tintedGlass"
    static let compactRows = "compactTorrentRows"
    static let torrentColumns = "torrentColumns"
    static let deleteFilesDefault = "deleteFilesDefault"
    static let searchDefaultType = "searchDefaultType"
    static let playbackPreference = "playbackPreference"
}

enum PosterSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var width: CGFloat {
        switch self { case .small: 120; case .medium: 160; case .large: 210 }
    }
    var label: String { rawValue.capitalized }
}

enum LibraryLayout: String, CaseIterable, Identifiable {
    case grid, list
    var id: String { rawValue }
    var symbol: String { self == .grid ? "square.grid.3x3" : "list.bullet" }
}

enum DashboardCard: String, CaseIterable, Identifiable, Codable {
    case nowPlaying, transfer, health, queue, upcoming, requests, recentlyAdded, disk, indexers
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nowPlaying: String(localized: "Now Playing")
        case .transfer: String(localized: "Transfers")
        case .health: String(localized: "Health")
        case .queue: String(localized: "Download Queue")
        case .upcoming: String(localized: "Upcoming")
        case .requests: String(localized: "Pending Requests")
        case .recentlyAdded: String(localized: "Recently Downloaded")
        case .disk: String(localized: "Disk Space")
        case .indexers: String(localized: "Indexers")
        }
    }
    var symbol: String {
        switch self {
        case .nowPlaying: "play.tv"
        case .transfer: "arrow.up.arrow.down"
        case .health: "heart.text.square"
        case .queue: "list.bullet.below.rectangle"
        case .upcoming: "calendar.badge.clock"
        case .requests: "tray.and.arrow.down"
        case .recentlyAdded: "checkmark.seal"
        case .disk: "internaldrive"
        case .indexers: "antenna.radiowaves.left.and.right"
        }
    }
}

/// A Codable list stored in AppStorage as JSON.
struct StoredList<T: Codable & Hashable>: RawRepresentable {
    var items: [T]
    init(_ items: [T]) { self.items = items }
    init?(rawValue: String) {
        guard let d = rawValue.data(using: .utf8), let v = try? JSONDecoder().decode([T].self, from: d) else { return nil }
        items = v
    }
    var rawValue: String {
        (try? String(decoding: JSONEncoder().encode(items), as: UTF8.self)) ?? "[]"
    }
}

extension ServiceKind {
    /// Products with a working provider in this build. Extended as providers land.
    static var supported: [ServiceKind] { ProviderRegistry.implemented }

    var isSupported: Bool { Self.supported.contains(self) }

    var symbol: String {
        switch self {
        case .plex: "play.rectangle.on.rectangle"
        case .jellyfin: "play.square.stack"
        case .emby: "play.tv.fill"
        case .radarr: "film.stack"
        case .sonarr: "play.tv"
        case .lidarr: "music.note.list"
        case .readarr: "books.vertical"
        case .bazarr: "captions.bubble"
        case .seerr: "sparkles.tv"
        case .ombi: "tray.full"
        case .prowlarr: "antenna.radiowaves.left.and.right"
        case .jackett: "antenna.radiowaves.left.and.right.circle"
        case .qbittorrent: "arrow.up.arrow.down.circle"
        case .transmission: "arrow.down.forward.and.arrow.up.backward.circle"
        case .deluge: "drop.circle"
        case .rtorrent: "arrow.triangle.2.circlepath.circle"
        case .sabnzbd: "newspaper"
        case .nzbget: "newspaper.circle"
        case .maintainerr: "trash.circle"
        case .tautulli: "chart.bar.xaxis"
        case .jellystat: "chart.line.uptrend.xyaxis"
        case .portainer: "shippingbox"
        }
    }

    var tint: Color {
        switch self {
        case .plex: .orange
        case .jellyfin: .purple
        case .emby: .green
        case .radarr: .yellow
        case .sonarr: .cyan
        case .lidarr: .green
        case .readarr: .red
        case .bazarr: .mint
        case .seerr: .indigo
        case .ombi: .gray
        case .prowlarr: .orange
        case .jackett: .brown
        case .qbittorrent: .blue
        case .transmission: .red
        case .deluge: .teal
        case .rtorrent: .gray
        case .sabnzbd: .yellow
        case .nzbget: .green
        case .maintainerr: .pink
        case .tautulli: .orange
        case .jellystat: .purple
        case .portainer: .blue
        }
    }
}
