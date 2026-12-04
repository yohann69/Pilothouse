import SwiftUI
import PilothouseKit
import PilothouseUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.sidebarHidden) private var hidden = StoredList<Section>([])
    @AppStorage(Prefs.sidebarOrder) private var order = StoredList<Section>(Section.allCases)
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    private var visibleSections: [Section] {
        let ordered = order.items + Section.allCases.filter { !order.items.contains($0) }
        return ordered.filter { $0.mode == app.mode && !hidden.items.contains($0) && app.isAvailable($0) }
    }

    private var groups: [(String, [Section])] {
        var out: [(String, [Section])] = []
        for s in visibleSections {
            if let i = out.firstIndex(where: { $0.0 == s.group }) { out[i].1.append(s) } else { out.append((s.group, [s])) }
        }
        return out
    }

    var body: some View {
        @Bindable var app = app
        Group {
            if app.mode == .library && app.hasAnyService {
                CinemaRoot().transition(.opacity)
            } else {
                manage.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.45), value: app.mode)
        .overlay {
            if app.showCommandPalette { CommandPalette().transition(.opacity) }
        }
        #if DEBUG
        .overlay { if let f = ProcessInfo.processInfo.environment["PILOTHOUSE_MPV_TEST"] { MPVTestView(path: f) } }
        .overlay { if ProcessInfo.processInfo.environment["PILOTHOUSE_DEMO_TIMELINE"] != nil { TimelinePreviewOverlay() } }
        #endif
        .sheet(isPresented: $app.showAddTorrent) {
            if let store = app.torrents {
                AddTorrentSheet(store: store, initialMagnet: app.pendingMagnet, initialFiles: app.pendingTorrentFiles)
                    .onDisappear {
                        app.pendingMagnet = nil
                        app.pendingTorrentFiles = []
                    }
            } else {
                NotConfiguredView(service: .qbittorrent).frame(width: 420, height: 300)
            }
        }
        .task {
            PlaybackLauncher.handler = { item, server, fromStart, mediaIndex, audio, subtitle in
                openWindow(id: "player", value: PlaybackRequest(server: server, itemID: item.id, fromStart: fromStart,
                                                                mediaIndex: mediaIndex, audioStreamID: audio, subtitleStreamID: subtitle))
            }
            if let seerr = app.seerr { await seerr.loadBasics() }
            #if DEBUG
            if ProcessInfo.processInfo.environment["PILOTHOUSE_PALETTE"] != nil {
                try? await Task.sleep(for: .seconds(3)); app.showCommandPalette = true
            }
            #endif
        }
    }

    /// Manage mode: sidebar + detail.
    private var manage: some View {
        @Bindable var app = app
        return NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: sidebarSelection) {
                ForEach(groups, id: \.0) { group in
                    SwiftUI.Section(group.0) {
                        ForEach(group.1.filter { $0 != .mediaLibrary }) { section in
                            Label(section.title, systemImage: section.symbol)
                                .badge(badge(for: section))
                                .tag(SidebarTag.section(section))
                        }
                    }
                    if app.mode == .library && group.0 == Section.home.group {
                        ForEach(app.allMediaServers, id: \.config.id) { server in
                            SwiftUI.Section(app.allMediaServers.count > 1 ? server.name : "Library") {
                                ForEach(server.libraries) { lib in
                                    Label(lib.title, systemImage: lib.type.symbol)
                                        .tag(SidebarTag.library(LibraryRef(server: server.config.id, library: lib.id)))
                                }
                            }
                        }
                    }
                }
                // Music libraries of the media servers, playable right here.
                if app.mode == .manage {
                    let music = app.allMediaServers.flatMap { s in s.libraries.filter { $0.type == .music }.map { (s, $0) } }
                    if !music.isEmpty {
                        SwiftUI.Section("Listen") {
                            ForEach(music, id: \.1.id) { server, lib in
                                Label(music.count > 1 && app.allMediaServers.count > 1 ? "\(lib.title) · \(server.name)" : lib.title, systemImage: "music.note.house")
                                    .tag(SidebarTag.library(LibraryRef(server: server.config.id, library: lib.id)))
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
            .safeAreaInset(edge: .top) { ModeSwitcher().padding(.horizontal, 10).padding(.bottom, 6) }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    ManageMiniPlayer()
                    SidebarFooter()
                }
                .animation(Motion.bold, value: MusicPlayer.shared.current == nil)
            }
            .animation(Motion.bold, value: app.mode)
        } detail: {
            Group {
                if !app.hasAnyService {
                    WelcomeView()
                } else {
                    let section = app.selection ?? .dashboard
                    detail(for: section)
                        .id("\(section.rawValue)-\(section.requires.first.flatMap { app.activeID($0)?.uuidString } ?? "")")
                        // Sections cross-fade with a small lift instead of swapping at once.
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)).combined(with: .scale(scale: 0.99, anchor: .top)),
                                                removal: .opacity))
                        .toolbar {
                            if let kind = section.requires.first, app.instances(kind).count > 1 {
                                ToolbarItem(placement: .navigation) { InstancePicker(kind: kind) }
                            }
                        }
                }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.9), value: app.selection)
            .animation(.spring(response: 0.42, dampingFraction: 0.9), value: app.selectedLibrary)
            .overlay(alignment: .bottom) { ToastOverlay() }
            .swipeBack(enabled: !(app.paths[app.selection ?? .dashboard]?.isEmpty ?? true)) {
                let section = app.selection ?? .dashboard
                withAnimation(Motion.smooth) { app.paths[section]?.removeLast() }
            }
        }
        // Media server libraries feed the Listen section and the music player.
        .task(id: app.allMediaServers.map(\.config.id)) {
            await withTaskGroup(of: Void.self) { g in for s in app.allMediaServers { g.addTask { await s.load() } } }
            // A library selection that no longer exists in Manage (server removed, or no music library): go to the Dashboard.
            if app.mode == .manage, app.selection == .mediaLibrary,
               !app.allMediaServers.contains(where: { $0.libraries.contains { $0.type == .music } }) {
                app.selection = .dashboard
            }
        }
        .onChange(of: visibleSections) { _, new in
            if let sel = app.selection, sel != .mediaLibrary, !new.contains(sel) { app.selection = new.first }
        }
    }

    /// Maps sidebar rows (sections and media-server libraries) to the app's selection.
    private var sidebarSelection: Binding<SidebarTag?> {
        Binding(
            get: {
                if app.selection == .mediaLibrary, let l = app.selectedLibrary { return .library(l) }
                return app.selection.map { .section($0) }
            },
            set: { tag in
                switch tag {
                case .section(let s): app.selection = s
                case .library(let l): app.selectedLibrary = l; app.selection = .mediaLibrary
                case nil: break
                }
            })
    }

    private func badge(for section: Section) -> Int {
        switch section {
        case .requests: app.seerr?.counts?.pending ?? 0
        case .torrents: app.torrents?.downloading.count ?? 0
        default: 0
        }
    }

    @ViewBuilder
    private func detail(for section: Section) -> some View {
        switch section {
        case .home: LibraryHomeView()
        case .mediaLibrary:
            // The saved library may belong to a server that was removed: fall back to the first one shown in the sidebar.
            let fallback = app.allMediaServers.lazy.flatMap { s in s.libraries.filter { app.mode == .library || $0.type == .music }.map { LibraryRef(server: s.config.id, library: $0.id) } }.first
            if let ref = app.selectedLibrary.flatMap({ app.mediaServer($0.server) != nil ? $0 : nil }) ?? fallback { MediaLibraryView(ref: ref).id(ref) }
            else { ContentUnavailableView("Choose a Library", systemImage: "rectangle.stack", description: Text("Pick a library in the sidebar.")) }
        case .browseMovies: LibraryBrowseView(kind: .movies)
        case .browseShows: LibraryBrowseView(kind: .shows)
        case .dashboard: DashboardView()
        case .calendar: CalendarView()
        case .activity: ActivityView()
        case .movies:
            if let s = app.radarr { MoviesView(store: s) } else { NotConfiguredView(service: .radarr) }
        case .series:
            if let s = app.sonarr { SeriesListView(store: s) } else { NotConfiguredView(service: .sonarr) }
        case .upgrades: UpgradesView()
        case .discover:
            if let s = app.seerr { DiscoverView(store: s) } else { NotConfiguredView(service: .seerr) }
        case .requests:
            if let s = app.seerr { RequestsView(store: s) } else { NotConfiguredView(service: .seerr) }
        case .issues:
            if let s = app.seerr { IssuesView(store: s) } else { NotConfiguredView(service: .seerr) }
        case .downloads: DownloadsHubView()
        case .maintenance: MaintenanceView()
        case .music: MusicView()
        case .subtitles: SubtitlesView()
        case .storage: StorageInsightsView()
        case .jackett: JackettView()
        case .ombi: OmbiRequestsView()
        case .viewing: ViewingInsightsView()
        case .torrents:
            if let s = app.torrents { TorrentsView(store: s) } else { NotConfiguredView(service: .qbittorrent) }
        case .search:
            if let s = app.prowlarr { IndexerSearchView(store: s) } else { NotConfiguredView(service: .prowlarr) }
        case .indexers:
            if let s = app.prowlarr { IndexersView(store: s) } else { NotConfiguredView(service: .prowlarr) }
        case .system: SystemView()
        }
    }
}

/// Live transfer summary pinned to the bottom of the sidebar.
struct SidebarFooter: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let t = app.torrents, t.state == .loaded {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(Fmt.speed(t.server.dlSpeed), systemImage: "arrow.down")
                        .foregroundStyle(.blue)
                    Spacer()
                    Label(Fmt.speed(t.server.upSpeed), systemImage: "arrow.up")
                        .foregroundStyle(.green)
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .contentTransition(.numericText())
                if t.server.useAltSpeedLimits {
                    Label("Alternative speed limits on", systemImage: "tortoise.fill")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            .padding(10)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
            .padding(10)
        }
    }
}

/// First run: finds the services on your network (and on this Mac) and adds them in one go.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @State private var found: [DiscoveredService] = []
    @State private var chosen = Set<String>()
    @State private var keys: [String: String] = [:]
    @State private var users: [String: String] = [:]
    @State private var passwords: [String: String] = [:]
    @State private var scanning = false
    @State private var scanned = false

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "sparkles.tv")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
                .padding(24)
                .glassEffect(.regular.tint(.accentColor.opacity(0.15)), in: .circle)
            Text("Welcome to Pilothouse").font(.largeTitle.bold())
            Text("Let's find your media stack. Pilothouse looks for Plex, Jellyfin, Radarr, Sonarr, Lidarr, Prowlarr, Seerr, Bazarr, download clients and more on your network.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 560)
            if scanning || !found.isEmpty {
                VStack(spacing: 0) {
                    HStack {
                        Text(scanning ? "Searching your network…" : "Found \(found.count) service\(found.count == 1 ? "" : "s")").font(.headline)
                        if scanning { ProgressView().controlSize(.small) }
                        Spacer()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    Divider()
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(found) { d in row(d); Divider() }
                        }
                    }
                    .frame(maxHeight: 300)
                }
                .frame(width: 620)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else if scanned {
                Text("Nothing answered on the usual ports. Add your servers manually or import an nzb360 backup.")
                    .foregroundStyle(.secondary)
            }
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    if !chosen.isEmpty {
                        Button { addChosen() } label: { Label("Add \(chosen.count) Service\(chosen.count == 1 ? "" : "s")", systemImage: "plus.circle.fill") }
                            .buttonStyle(.glassProminent)
                    } else {
                        Button { scan() } label: { Label(scanned ? "Search Again" : "Find My Services", systemImage: "dot.radiowaves.left.and.right") }
                            .buttonStyle(.glassProminent).disabled(scanning)
                    }
                    ImportBackupButton().buttonStyle(.glass)
                    SettingsLink { Label("Add Manually…", systemImage: "server.rack") }.buttonStyle(.glass)
                }
                .controlSize(.large)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: found.count)
        .task { if !scanned { scan() } }
    }

    private func row(_ d: DiscoveredService) -> some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { chosen.contains(d.id) }, set: { if $0 { chosen.insert(d.id) } else { chosen.remove(d.id) } }))
                .labelsHidden()
            Image(systemName: d.kind.symbol).foregroundStyle(d.kind.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.kind.displayName + (d.version.map { " \($0)" } ?? "")).font(.body.weight(.medium))
                Text(d.url).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if d.kind.usesSignIn {
                Text("Sign in after adding").font(.caption).foregroundStyle(.secondary)
            } else if d.kind.usesAPIKey && d.apiKey == nil {
                TextField("", text: Binding(get: { keys[d.id] ?? "" }, set: { keys[d.id] = $0 }), prompt: Text("API key"))
                    .textFieldStyle(.roundedBorder).frame(width: 190)
            } else if d.kind.usesLogin {
                if d.kind.usesUsername {
                    TextField("", text: Binding(get: { users[d.id] ?? "" }, set: { users[d.id] = $0 }), prompt: Text("User"))
                        .textFieldStyle(.roundedBorder).frame(width: 90)
                }
                SecureField("", text: Binding(get: { passwords[d.id] ?? "" }, set: { passwords[d.id] = $0 }), prompt: Text("Password"))
                    .textFieldStyle(.roundedBorder).frame(width: 100)
            } else if d.apiKey != nil {
                Label("Key found", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func scan() {
        scanning = true
        found = []; chosen = []
        Task {
            for await d in NetworkScanner.scan(extraHosts: ["127.0.0.1"]) where ServiceKind.supported.contains(d.kind) {
                found.append(d)
                chosen.insert(d.id)
            }
            scanning = false
            scanned = true
        }
    }

    private func addChosen() {
        for d in found where chosen.contains(d.id) {
            var c = ServiceConfig(kind: d.kind, url: d.url)
            c.apiKey = d.apiKey ?? keys[d.id] ?? ""
            c.username = users[d.id] ?? (d.kind == .qbittorrent ? "admin" : "")
            c.password = passwords[d.id] ?? ""
            app.upsert(c)
        }
        app.flash("Added \(chosen.count) service\(chosen.count == 1 ? "" : "s")")
        if found.contains(where: { chosen.contains($0.id) && $0.kind.usesSignIn }) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }
}


/// Switches which server a section shows when several are configured.
struct InstancePicker: View {
    let kind: ServiceKind
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            ForEach(app.instances(kind)) { c in
                Button {
                    app.setActive(kind, c.id)
                } label: {
                    if app.activeID(kind) == c.id { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                }
            }
            Divider()
            SettingsLink { Text("Manage Connections…") }
        } label: {
            Label(app.config(kind)?.name ?? kind.displayName, systemImage: kind.symbol)
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Choose which \(kind.displayName) server to show")
    }
}


/// Glass segmented control switching between Library and Manage (⌘⇧M).
/// The selection pill morphs between the two segments.
struct ModeSwitcher: View {
    @Environment(AppModel.self) private var app
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(AppMode.allCases) { mode in
                    let selected = app.mode == mode
                    Button {
                        guard !selected else { return }
                        app.toggleMode()
                    } label: {
                        Label(mode.title, systemImage: mode.symbol)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .background {
                        if selected {
                            Capsule().fill(.clear)
                                .glassEffect(.regular.tint(.accentColor.opacity(0.25)).interactive(), in: .capsule)
                                .glassEffectID("mode-pill", in: glass)
                        }
                    }
                    .help(mode == .library ? "Watch and browse (⌘⇧M)" : "Manage your services (⌘⇧M)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .glassEffect(.regular, in: .capsule)
        }
        .labelStyle(.titleAndIcon)
    }
}


enum SidebarTag: Hashable {
    case section(Section)
    case library(LibraryRef)
}

extension MSLibraryType {
    var symbol: String {
        switch self {
        case .movies: "film"
        case .shows: "tv"
        case .music: "music.note"
        case .photos: "photo"
        case .mixed: "rectangle.stack"
        case .other: "folder"
        }
    }
}
