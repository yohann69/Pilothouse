import SwiftUI
import PilothouseKit
import PilothouseUI
import UserNotifications

/// Sidebar destinations.
enum Section: String, CaseIterable, Identifiable, Codable, Hashable {
    // Library mode
    case home, mediaLibrary, browseMovies, browseShows
    // Manage mode
    case dashboard, calendar, activity
    case movies, series, upgrades
    case discover, requests, issues
    case torrents, downloads
    case maintenance, music, subtitles, storage, jackett, ombi, viewing
    case search, indexers
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: String(localized: "Home")
        case .mediaLibrary: String(localized: "Library")
        case .browseMovies: String(localized: "Movies")
        case .browseShows: String(localized: "Shows")
        case .dashboard: String(localized: "Dashboard")
        case .calendar: String(localized: "Calendar")
        case .activity: String(localized: "Activity")
        case .movies: String(localized: "Movies")
        case .series: String(localized: "Series")
        case .upgrades: String(localized: "Upgrades")
        case .discover: String(localized: "Discover")
        case .requests: String(localized: "Requests")
        case .issues: String(localized: "Issues")
        case .torrents: String(localized: "Torrents")
        case .downloads: String(localized: "All Downloads")
        case .maintenance: String(localized: "Maintenance")
        case .music: String(localized: "Music")
        case .subtitles: String(localized: "Subtitles")
        case .storage: String(localized: "Storage")
        case .jackett: String(localized: "Jackett")
        case .ombi: String(localized: "Ombi Requests")
        case .viewing: String(localized: "Viewing")
        case .search: String(localized: "Search")
        case .indexers: String(localized: "Indexers")
        case .system: String(localized: "System")
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .mediaLibrary: "rectangle.stack"
        case .browseMovies: "film"
        case .browseShows: "tv"
        case .dashboard: "square.grid.2x2"
        case .calendar: "calendar"
        case .activity: "arrow.down.circle.dotted"
        case .movies: "film"
        case .series: "tv"
        case .upgrades: "arrow.up.right.circle"
        case .discover: "sparkles"
        case .requests: "tray.and.arrow.down"
        case .issues: "exclamationmark.bubble"
        case .torrents: "arrow.up.arrow.down.circle"
        case .downloads: "tray.and.arrow.down.fill"
        case .maintenance: "hourglass"
        case .music: "music.note.list"
        case .subtitles: "captions.bubble"
        case .storage: "internaldrive"
        case .jackett: "magnifyingglass.circle"
        case .ombi: "tray.full"
        case .viewing: "chart.bar.xaxis"
        case .search: "magnifyingglass"
        case .indexers: "list.bullet.rectangle"
        case .system: "server.rack"
        }
    }

    var group: String {
        switch self {
        case .home: String(localized: "Watch")
        case .mediaLibrary, .browseMovies, .browseShows: String(localized: "Library")
        case .dashboard, .calendar, .activity: String(localized: "Overview")
        case .movies, .series, .upgrades: String(localized: "Collection")
        case .discover, .requests, .issues: String(localized: "Seerr")
        case .torrents, .downloads: String(localized: "Downloads")
        case .maintenance, .subtitles, .storage: String(localized: "Library Care")
        case .jackett: String(localized: "Prowlarr")
        case .ombi: String(localized: "Seerr")
        case .viewing: String(localized: "Overview")
        case .music: String(localized: "Collection")
        case .search, .indexers: String(localized: "Prowlarr")
        case .system: String(localized: "Server")
        }
    }

    /// Service(s) required for this section to be useful.
    var requires: [ServiceKind] {
        switch self {
        case .dashboard, .calendar, .activity, .system, .home, .mediaLibrary: []
        case .browseMovies: [.radarr]
        case .browseShows: [.sonarr]
        case .movies: [.radarr]
        case .series: [.sonarr]
        // Either service is enough (see isAvailable).
        case .upgrades: []
        case .discover, .requests, .issues: [.seerr]
        case .torrents: [.qbittorrent]
        case .downloads: []
        case .maintenance: [.maintainerr]
        case .music: [.lidarr]
        case .subtitles: [.bazarr]
        case .storage: []
        case .jackett: [.jackett]
        case .ombi: [.ombi]
        case .viewing: [.tautulli]
        case .search, .indexers: [.prowlarr]
        }
    }

    /// Which mode the section belongs to.
    var mode: AppMode {
        switch self {
        case .home, .mediaLibrary, .browseMovies, .browseShows: .library
        default: .manage
        }
    }

    static func sections(in mode: AppMode) -> [Section] { allCases.filter { $0.mode == mode } }

    var shortcut: KeyEquivalent? {
        switch self {
        case .home: "1"
        case .browseMovies: "2"
        case .browseShows: "3"
        case .dashboard: "1"
        case .movies: "2"
        case .series: "3"
        case .discover: "4"
        case .requests: "5"
        case .torrents: "6"
        case .search: "7"
        case .calendar: "8"
        case .activity: "9"
        default: nil
        }
    }
}

struct Toast: Identifiable, Equatable {
    enum Style { case success, error, info }
    let id = UUID()
    var message: String
    var style: Style
    /// Optional inline action, e.g. "Undo".
    var actionTitle: String?
    var action: (() -> Void)?
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id && a.message == b.message }
}

/// Root application state: service configuration, per-service stores, toasts and navigation.
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var services: [ServiceConfig] = []
    /// Current mode; each mode remembers its own selection.
    var mode: AppMode = AppMode(rawValue: UserDefaults.standard.string(forKey: "appMode") ?? "") ?? .manage {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "appMode")
            selection = mode == .library ? librarySelection : manageSelection
        }
    }
    private var librarySelection: Section = Section(rawValue: UserDefaults.standard.string(forKey: "librarySelection") ?? "") ?? .home
    private var manageSelection: Section = Section(rawValue: UserDefaults.standard.string(forKey: "manageSelection") ?? "") ?? .dashboard
    var selection: Section? {
        didSet {
            guard let s = selection else { return }
            // A media-server library opens in either mode (music libraries are listed under Listen in Manage).
            let home = s == .mediaLibrary ? mode : s.mode
            if home != mode { mode = home; return }
            if home == .library { librarySelection = s } else { manageSelection = s }
            UserDefaults.standard.set(s.rawValue, forKey: home == .library ? "librarySelection" : "manageSelection")
        }
    }
    /// Navigation stacks per section, owned here so deep links and restoration can drive them.
    var paths: [Section: NavigationPath] = [:]
    /// Torrent to reveal in the Torrents section (set by deep links / cross-links).
    var focusedTorrent: String?

    func path(_ section: Section) -> Binding<NavigationPath> {
        Binding(get: { self.paths[section] ?? NavigationPath() }, set: { self.paths[section] = $0 })
    }

    func toggleMode() { withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) { mode = mode == .library ? .manage : .library } }
    var toasts: [Toast] = []
    var pendingMagnet: String?
    var pendingTorrentFiles: [URL] = []
    var showAddTorrent = false
    var showQBOptions = false
    /// RSS reader, search plugins or torrent creator sheet on the Torrents screen.
    var torrentTool: TorrentTool?
    var globalSearchText = ""
    var showCommandPalette = false
    /// A title the command palette asked the Library to open.
    var pendingCinemaItem: CinemaItem?

    /// Every configured instance's store, keyed by config id.
    private(set) var radarrStores: [UUID: RadarrStore] = [:]
    private(set) var sonarrStores: [UUID: SonarrStore] = [:]
    private(set) var seerrStores: [UUID: SeerrStore] = [:]
    private(set) var torrentStores: [UUID: TorrentStore] = [:]
    private(set) var prowlarrStores: [UUID: ProwlarrStore] = [:]
    private(set) var mediaServerStores: [UUID: MediaServerStore] = [:]
    /// Selected media-server library when `selection == .mediaLibrary`.
    var selectedLibrary: LibraryRef? {
        didSet { if let v = selectedLibrary, let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: "selectedLibrary") } }
    }
    /// On-disk cache for instant launch.
    let localStore: LocalStore? = try? LocalStore(url: URL.applicationSupportDirectory.appending(path: "Pilothouse/cache.sqlite"))
    /// Cross-service identity index.
    let graph = MediaGraph()
    /// Which instance each section shows, per service kind.
    private(set) var activeIDs: [ServiceKind: UUID] = [:]

    // Active instance (what the per-service sections display).
    var radarr: RadarrStore? { activeStore(.radarr, radarrStores) }
    var sonarr: SonarrStore? { activeStore(.sonarr, sonarrStores) }
    var seerr: SeerrStore? { activeStore(.seerr, seerrStores) }
    var torrents: TorrentStore? { activeStore(.qbittorrent, torrentStores) }
    var prowlarr: ProwlarrStore? { activeStore(.prowlarr, prowlarrStores) }
    /// Every connected media server (Plex, Jellyfin, Emby), in settings order.
    var allMediaServers: [MediaServerStore] {
        services.filter { $0.kind.family == .mediaServer && $0.isConfigured }.compactMap { mediaServerStores[$0.id] }
    }
    var hasMediaServer: Bool { !allMediaServers.isEmpty }
    func mediaServer(_ id: UUID) -> MediaServerStore? { mediaServerStores[id] }

    // All instances, in settings order (used by aggregate screens).
    var allRadarr: [RadarrStore] { ordered(.radarr, radarrStores) }
    var allSonarr: [SonarrStore] { ordered(.sonarr, sonarrStores) }
    var allTorrents: [TorrentStore] { ordered(.qbittorrent, torrentStores) }
    var allProwlarr: [ProwlarrStore] { ordered(.prowlarr, prowlarrStores) }
    var allSeerr: [SeerrStore] { ordered(.seerr, seerrStores) }

    private func ordered<S>(_ kind: ServiceKind, _ dict: [UUID: S]) -> [S] {
        instances(kind).compactMap { dict[$0.id] }
    }

    private func activeStore<S>(_ kind: ServiceKind, _ dict: [UUID: S]) -> S? {
        if let id = activeIDs[kind], let s = dict[id] { return s }
        return instances(kind).first.flatMap { dict[$0.id] }
    }

    private let fileURL: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "Pilothouse", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "services.json")
        // One-time migration from earlier names of the app.
        for old in ["Arrcade", "nbz360"] {
            let legacy = URL.applicationSupportDirectory.appending(path: "\(old)/services.json")
            if !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: legacy.path) {
                try? FileManager.default.copyItem(at: legacy, to: file)
            }
        }
        return file
    }()

    private init() {
        selection = mode == .library ? librarySelection : manageSelection
        if let d = UserDefaults.standard.data(forKey: "selectedLibrary") { selectedLibrary = try? JSONDecoder().decode(LibraryRef.self, from: d) }
        load()
        if let raw = UserDefaults.standard.dictionary(forKey: "activeInstances") as? [String: String] {
            for (k, v) in raw { if let kind = ServiceKind(rawValue: k), let id = UUID(uuidString: v) { activeIDs[kind] = id } }
        }
        ProviderSetup.registerMediaServers()
        rebuildStores()
    }

    // MARK: Config

    /// Enabled + complete instances of a service, in user order.
    func instances(_ kind: ServiceKind) -> [ServiceConfig] {
        services.filter { $0.kind == kind && $0.isConfigured }
    }

    /// All saved connections of a kind (including disabled/incomplete ones).
    func connections(_ kind: ServiceKind) -> [ServiceConfig] {
        services.filter { $0.kind == kind }
    }

    /// The active instance's config.
    func config(_ kind: ServiceKind) -> ServiceConfig? {
        let list = instances(kind)
        if let id = activeIDs[kind], let c = list.first(where: { $0.id == id }) { return c }
        return list.first ?? connections(kind).first
    }

    func activeID(_ kind: ServiceKind) -> UUID? { config(kind)?.id }

    func setActive(_ kind: ServiceKind, _ id: UUID) {
        activeIDs[kind] = id
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: activeIDs.map { ($0.key.rawValue, $0.value.uuidString) }), forKey: "activeInstances")
    }

    func isConfigured(_ kind: ServiceKind) -> Bool { !instances(kind).isEmpty }

    var hasAnyService: Bool { services.contains { $0.isConfigured } }

    func isAvailable(_ section: Section) -> Bool {
        switch section {
        case .mediaLibrary: return hasMediaServer
        // Shown once more than one client (or any non-qBittorrent client) is connected.
        case .downloads:
            let clients = DownloadClientFactory.kinds.flatMap { instances($0) }
            return clients.count > 1 || clients.contains { $0.kind != .qbittorrent }
        case .upgrades: return isConfigured(.radarr) || isConfigured(.sonarr)
        case .browseMovies, .browseShows: return !hasMediaServer && section.requires.allSatisfy(isConfigured)
        default: return section.requires.allSatisfy(isConfigured)
        }
    }

    /// Insert or update a connection (matched by id).
    func upsert(_ config: ServiceConfig) {
        if let i = services.firstIndex(where: { $0.id == config.id }) {
            services[i] = config
        } else {
            services.append(config)
        }
        save()
        rebuildStores()
    }

    func remove(id: UUID) {
        services.removeAll { $0.id == id }
        save()
        rebuildStores()
    }

    func move(kind: ServiceKind, from: IndexSet, to: Int) {
        var list = connections(kind)
        list.move(fromOffsets: from, toOffset: to)
        services = services.filter { $0.kind != kind } + list
        save()
        rebuildStores()
    }

    /// Suggested name for a new connection ("Radarr", "Radarr 2", …).
    func suggestedName(_ kind: ServiceKind) -> String {
        let n = connections(kind).count
        return n == 0 ? kind.displayName : "\(kind.displayName) \(n + 1)"
    }

    /// `PILOTHOUSE_FIXTURES=<base port>`: use in-memory connections to a running `pilothouse-fixtures serve --base-port <port>`
    /// (radarr, sonarr, prowlarr, seerr, qbittorrent on consecutive ports). Saved connections are never read or written.
    static let fixtureBasePort: Int? = ProcessInfo.processInfo.environment["PILOTHOUSE_FIXTURES"].flatMap(Int.init)
        ?? (ProcessInfo.processInfo.environment["PILOTHOUSE_EMPTY"] != nil ? 0 : nil)

    private func load() {
        if Self.fixtureBasePort == 0 { services = []; return }   // first-run experience, saved connections untouched
        if let base = Self.fixtureBasePort {
            let kinds: [ServiceKind] = [.radarr, .sonarr, .prowlarr, .seerr, .qbittorrent]
            services = kinds.enumerated().map { i, k in
                ServiceConfig(kind: k, name: "\(k.displayName) (fixtures)", url: "http://127.0.0.1:\(base + i)",
                              apiKey: "fixture", username: "fixture", password: "fixture")
            }
            // Test containers started by Scripts/ci/bootstrap-services.sh (PILOTHOUSE_CI_<KIND>_URL / _API_KEY…).
            let env = ProcessInfo.processInfo.environment
            for k in ServiceKind.allCases where !kinds.contains(k) {
                let prefix = "PILOTHOUSE_CI_\(k.rawValue.uppercased())"
                guard let url = env[prefix + "_URL"] else { continue }
                var c = ServiceConfig(kind: k, name: "\(k.displayName) (container)", url: url, apiKey: env[prefix + "_API_KEY"] ?? "",
                                      username: env[prefix + "_USERNAME"] ?? "", password: env[prefix + "_PASSWORD"] ?? "")
                if let token = env[prefix + "_TOKEN"] { c.token = token }   // signed-in servers (Plex, Jellyfin, Emby)
                services.append(c)
            }
            return
        }
        guard let data = try? Data(contentsOf: fileURL),
              let raw = try? JSONDecoder().decode([JSONValue].self, from: data) else { return }
        // Decode each connection on its own so an unknown product (newer version) doesn't wipe the rest.
        services = raw.compactMap { try? $0.decode(ServiceConfig.self) }
    }

    private func save() {
        guard Self.fixtureBasePort == nil else { return }
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(services).write(to: fileURL, options: [.atomic])
            // API keys / passwords live here: keep the file private to the user.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            flash("Couldn't save settings: \(error.localizedDescription)", .error)
        }
    }

    /// Re-create stores for new/changed connections, keep the others (and their caches).
    private func rebuildStores() {
        func sync<S>(_ kind: ServiceKind, _ dict: inout [UUID: S], config: (S) -> ServiceConfig, make: (ServiceConfig) -> S, drop: (S) -> Void = { _ in }) {
            let wanted = instances(kind)
            for (id, store) in dict where !wanted.contains(where: { $0.id == id && $0 == config(store) }) {
                drop(store)
                dict[id] = nil
            }
            for c in wanted where dict[c.id] == nil { dict[c.id] = make(c) }
        }
        sync(.radarr, &radarrStores, config: { $0.config }, make: RadarrStore.init)
        sync(.sonarr, &sonarrStores, config: { $0.config }, make: SonarrStore.init)
        sync(.seerr, &seerrStores, config: { $0.config }, make: SeerrStore.init)
        sync(.prowlarr, &prowlarrStores, config: { $0.config }, make: ProwlarrStore.init)
        for kind in ServiceKind.kinds(in: .mediaServer) {
            let wanted = instances(kind)
            for (id, store) in mediaServerStores where store.config.kind == kind && !wanted.contains(where: { $0.id == id && $0 == store.config }) {
                store.stopEvents()
                mediaServerStores[id] = nil
            }
            for c in wanted where mediaServerStores[c.id] == nil {
                if let provider = MediaServerFactory.make(c) {
                    let store = MediaServerStore(config: c, provider: provider, cache: localStore, graph: graph)
                    mediaServerStores[c.id] = store
                    store.startEvents()
                }
            }
        }
        sync(.qbittorrent, &torrentStores, config: { $0.config }, make: { c in
            let s = TorrentStore(config: c)
            s.startBackground()
            return s
        }, drop: { $0.stop() })
    }

    // MARK: Toasts

    func flash(_ message: String, _ style: Toast.Style = .success, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        let toast = Toast(message: message, style: style, actionTitle: actionTitle, action: action)
        withAnimation(.snappy) { toasts.append(toast) }
        Task {
            try? await Task.sleep(for: .seconds(action != nil ? 8 : style == .error ? 6 : 2.8))
            withAnimation(.smooth) { self.toasts.removeAll { $0.id == toast.id } }
        }
    }

    /// Run an async action, reporting success/failure as a toast.
    func run(_ success: String? = nil, _ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                if let success { flash(success) }
            } catch is CancellationError {
            } catch {
                flash(error.localizedDescription, .error)
            }
        }
    }

    // MARK: Incoming torrents

    func handle(url: URL) {
        if let link = DeepLink(url: url) {
            open(link)
        } else if url.scheme?.lowercased() == "magnet" {
            pendingMagnet = url.absoluteString
            pendingTorrentFiles = []
            selection = .torrents
            showAddTorrent = true
        } else if url.isFileURL, url.pathExtension.lowercased() == "torrent" {
            pendingTorrentFiles.append(url)
            pendingMagnet = nil
            selection = .torrents
            showAddTorrent = true
        }
    }

    // MARK: Notifications

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    nonisolated func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
