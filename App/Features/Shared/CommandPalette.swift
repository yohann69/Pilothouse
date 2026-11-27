import SwiftUI
import PilothouseKit
import PilothouseUI

/// ⌘K: one field to jump anywhere — titles from the whole library, every screen, and common actions.
struct CommandPalette: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool
    @State private var shown = false
    @State private var contentHeight: CGFloat = 200

    struct Command: Identifiable {
        enum Kind { case title(CinemaItem), action(() -> Void) }
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let poster: [URL?]
        let kind: Kind
        let group: String
    }

    private var commands: [Command] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [Command] = []
        // Titles
        if !q.isEmpty {
            let items = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app))
                .filter { $0.title.lowercased().contains(q) }
                .sorted { a, b in
                    let ap = a.title.lowercased().hasPrefix(q), bp = b.title.lowercased().hasPrefix(q)
                    return ap != bp ? ap : a.title < b.title
                }
            out += items.prefix(8).map { i in
                Command(id: "t\(i.id)", title: i.title, subtitle: i.metaLine, symbol: i.kind == .movie ? "film" : "tv",
                        poster: i.posters, kind: .title(i), group: "Titles")
            }
        }
        // Screens
        for s in Section.allCases where app.isAvailable(s) {
            let name = s.title + (s.mode == .library ? " (Library)" : "")
            out.append(Command(id: "s\(s.rawValue)", title: "Go to \(name)", subtitle: s.group, symbol: s.symbol, poster: [], kind: .action {
                if app.mode != s.mode { app.toggleMode() }
                app.selection = s
            }, group: "Screens"))
        }
        // Actions
        out.append(Command(id: "a-mode", title: app.mode == .library ? "Switch to Manage" : "Switch to Library", subtitle: "⇧⌘M",
                           symbol: "rectangle.2.swap", poster: [], kind: .action { app.toggleMode() }, group: "Actions"))
        if app.isConfigured(.qbittorrent) {
            out.append(Command(id: "a-add", title: "Add Torrent or Magnet…", subtitle: "⌘O", symbol: "plus.circle", poster: [],
                               kind: .action { app.selection = .torrents; app.showAddTorrent = true }, group: "Actions"))
            out.append(Command(id: "a-pause", title: "Pause All Torrents", subtitle: "qBittorrent", symbol: "pause.circle", poster: [],
                               kind: .action { app.torrents?.perform("Paused all") { try await $0.pause([]) } }, group: "Actions"))
            out.append(Command(id: "a-resume", title: "Resume All Torrents", subtitle: "qBittorrent", symbol: "play.circle", poster: [],
                               kind: .action { app.torrents?.perform("Resumed all") { try await $0.resume([]) } }, group: "Actions"))
            out.append(Command(id: "a-alt", title: "Toggle Alternative Speed Limits", subtitle: "⇧⌘L", symbol: "tortoise", poster: [],
                               kind: .action { app.torrents?.perform { try await $0.toggleAltSpeed() } }, group: "Actions"))
        }
        if app.isConfigured(.maintainerr) {
            out.append(Command(id: "a-rules", title: "Run Maintainerr Rules", subtitle: "Library Care", symbol: "hourglass", poster: [],
                               kind: .action { app.run("Rules are running") { try await MaintainerrHub.shared.client?.runRules() } }, group: "Actions"))
        }
        out.append(Command(id: "a-intro", title: "Replay Opening Animation", subtitle: "Help", symbol: "sparkles", poster: [],
                           kind: .action { NotificationCenter.default.post(name: .replayOpeningNight, object: nil) }, group: "Actions"))
        out.append(Command(id: "a-settings", title: "Open Settings", subtitle: "⌘,", symbol: "gearshape", poster: [],
                           kind: .action { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }, group: "Actions"))
        let order = ["Titles": 0, "Screens": 1, "Actions": 2]
        let kept = q.isEmpty ? out.filter { $0.group != "Titles" }
            : out.filter { $0.group == "Titles" || $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) }
        return kept.enumerated().sorted { (order[$0.element.group] ?? 9, $0.offset) < (order[$1.element.group] ?? 9, $1.offset) }.map(\.element)
    }

    var body: some View {
        let list = commands
        ZStack(alignment: .top) {
            Color.black.opacity(shown ? 0.35 : 0).ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                    TextField("Search titles, screens and actions", text: $query)
                        .textFieldStyle(.plain).font(.system(size: 20))
                        .focused($focused)
                        .onSubmit { run(list) }
                    Text("esc").font(.caption.monospaced()).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(["Titles", "Screens", "Actions"], id: \.self) { group in
                                let rows = list.enumerated().filter { $0.element.group == group }
                                if !rows.isEmpty {
                                    Text(group.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                                        .padding(.horizontal, 12).padding(.top, 8)
                                    ForEach(rows, id: \.element.id) { i, c in
                                        row(c, selected: i == selected)
                                            .id(i)
                                            .onTapGesture { selected = i; run(list) }
                                            .onHover { if $0 { selected = i } }
                                    }
                                }
                            }
                        }
                        .padding(8)
                        .id(query)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                    }
                    .frame(height: min(420, max(44, contentHeight)))
                    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: contentHeight)
                    .onChange(of: selected) { _, v in withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(v) } }
                }
            }
            .frame(width: 640)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
            .padding(.top, 110)
            .scaleEffect(shown ? 1 : 0.96, anchor: .top)
            .opacity(shown ? 1 : 0)
        }
        .onAppear {
            #if DEBUG
            if let q = ProcessInfo.processInfo.environment["PILOTHOUSE_PALETTE"] { query = q }
            #endif
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { shown = true }
            focused = true
        }
        .onChange(of: query) { selected = 0 }
        .onKeyPress(.downArrow) { selected = min(selected + 1, max(0, list.count - 1)); return .handled }
        .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func row(_ c: Command, selected: Bool) -> some View {
        HStack(spacing: 12) {
            if !c.poster.isEmpty {
                RemoteImage(c.poster, pixelWidth: 92) { Image(systemName: c.symbol) }
                    .frame(width: 26, height: 39).clipShape(.rect(cornerRadius: 4))
            } else {
                Image(systemName: c.symbol).frame(width: 26).foregroundStyle(selected ? .white : .accentColor)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(c.title).font(.body.weight(.medium))
                Text(c.subtitle).font(.caption).foregroundStyle(selected ? .white.opacity(0.75) : .secondary).lineLimit(1)
            }
            Spacer()
            if selected { Image(systemName: "return").font(.caption).foregroundStyle(.white.opacity(0.8)) }
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(selected ? Color.accentColor : .clear, in: .rect(cornerRadius: 9))
        .contentShape(.rect)
    }

    private func run(_ list: [Command]) {
        guard list.indices.contains(selected) else { return }
        let c = list[selected]
        close()
        switch c.kind {
        case .action(let f): f()
        case .title(let item):
            if app.mode != .library { app.toggleMode() }
            app.pendingCinemaItem = item
        }
    }

    private func close() {
        withAnimation(.easeIn(duration: 0.15)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { app.showCommandPalette = false }
    }
}
