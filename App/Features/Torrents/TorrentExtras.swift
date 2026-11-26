import SwiftUI
import Charts
import UniformTypeIdentifiers
import PilothouseKit
import PilothouseUI

enum TorrentTool: String, Identifiable { case rss, search, creator; var id: String { rawValue } }

// MARK: - Inspector: Activity (speed graph + piece map)

struct TorrentActivityView: View {
    let store: TorrentStore
    let torrent: QBTorrent
    @State private var pieces: [UInt8] = []
    @State private var samples: [SpeedSample] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack {
                        Text("Speed").font(.headline)
                        Spacer()
                        Label(Fmt.speed(torrent.dlspeed), systemImage: "arrow.down").foregroundStyle(.blue)
                        Label(Fmt.speed(torrent.upspeed), systemImage: "arrow.up").foregroundStyle(.green)
                    }
                    .font(.caption.monospacedDigit())
                    if samples.count < 2 {
                        Text("No transfer activity recorded yet.").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        Chart(samples) { s in
                            AreaMark(x: .value("Time", s.date), y: .value("Down", s.down), series: .value("Dir", "Down"))
                                .foregroundStyle(.blue.opacity(0.25)).interpolationMethod(.monotone)
                            LineMark(x: .value("Time", s.date), y: .value("Down", s.down), series: .value("Dir", "Down"))
                                .foregroundStyle(.blue).interpolationMethod(.monotone)
                            LineMark(x: .value("Time", s.date), y: .value("Up", s.up), series: .value("Dir", "Up"))
                                .foregroundStyle(.green).interpolationMethod(.monotone)
                        }
                        .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let b = v.as(Int.self) { Text(Fmt.speed(b)) } } } }
                        .chartXAxis(.hidden)
                        .frame(height: 140)
                    }
                }
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack {
                        Text("Pieces").font(.headline)
                        Spacer()
                        if !pieces.isEmpty {
                            Text("\(pieces.filter { $0 == 2 }.count) / \(pieces.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    PieceMap(pieces: pieces).frame(height: 64)
                        .clipShape(.rect(cornerRadius: 6))
                    HStack(spacing: Space.s) {
                        legend(.green, "Have"); legend(.blue, "Downloading"); legend(.secondary.opacity(0.25), "Missing")
                    }
                    .font(.caption)
                }
            }
            .padding()
        }
        .task(id: torrent.hash) {
            while !Task.isCancelled {
                samples = store.torrentSamples[torrent.hash] ?? []
                if let p = try? await store.client.pieceStates(torrent.hash) { withAnimation(Motion.gentle) { pieces = p } }
                try? await Task.sleep(for: .seconds(torrent.progress >= 1 ? 10 : 2))
            }
        }
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10); Text(t).foregroundStyle(.secondary) }
    }
}

/// Draws piece states as columns; many pieces are binned so it stays crisp at any width.
struct PieceMap: View {
    let pieces: [UInt8]
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.secondary.opacity(0.15)))
            guard !pieces.isEmpty else { return }
            let columns = max(1, min(pieces.count, Int(size.width / 2)))
            let w = size.width / CGFloat(columns)
            for c in 0..<columns {
                let lo = c * pieces.count / columns, hi = max(lo + 1, (c + 1) * pieces.count / columns)
                let slice = pieces[lo..<min(hi, pieces.count)]
                let have = Double(slice.filter { $0 == 2 }.count) / Double(slice.count)
                let dl = slice.contains(1)
                let rect = CGRect(x: CGFloat(c) * w, y: 0, width: w + 0.5, height: size.height)
                if dl { ctx.fill(Path(rect), with: .color(.blue)) } else if have > 0 { ctx.fill(Path(rect), with: .color(.green.opacity(0.35 + 0.65 * have))) }
            }
        }
        .accessibilityLabel("\(pieces.filter { $0 == 2 }.count) of \(pieces.count) pieces downloaded")
    }
}

// MARK: - RSS reader + auto-download rules

struct RSSView: View {
    let store: TorrentStore
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var tree: [QBRSSNode] = []
    @State private var rules: [QBRSSRule] = []
    @State private var selectedFeed: String?
    @State private var mode = 0
    @State private var newFeedURL = ""
    @State private var editingRule: QBRSSRule?
    @State private var articleFilter = ""

    private var feeds: [QBRSSNode] { tree.flatMap(\.allFeeds) }
    private var articles: [(feed: QBRSSNode, article: QBRSSArticle)] {
        let source = selectedFeed.flatMap { p in feeds.filter { $0.path == p || $0.path.hasPrefix(p + "\\") } } ?? feeds
        let q = articleFilter.trimmingCharacters(in: .whitespaces)
        return source.flatMap { f in f.articles.map { (f, $0) } }
            .filter { q.isEmpty || $0.article.title.localizedCaseInsensitiveContains(q) }
            .sorted { ($0.article.date ?? .distantPast) > ($1.article.date ?? .distantPast) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $mode) { Text("Feeds").tag(0); Text("Download Rules").tag(1) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button { app.run("Feeds refreshed") { for f in feeds { try await store.client.rssRefresh(path: f.path) }; try await Task.sleep(for: .seconds(2)); await load() } } label: {
                    Label("Refresh All", systemImage: "arrow.clockwise")
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Space.m)
            Divider()
            if mode == 0 { feedsPane } else { rulesPane }
        }
        .frame(minWidth: 900, minHeight: 600)
        .task { await load() }
        .sheet(item: $editingRule) { r in
            RSSRuleEditor(rule: r, feeds: feeds, categories: store.categories.map(\.name), client: store.client) { saved in
                app.run("Rule saved") { try await store.client.rssSetRule(saved); await load() }
            }
        }
    }

    private var feedsPane: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selectedFeed) {
                    Label("All Articles", systemImage: "tray.full").tag(Optional<String>.none)
                    OutlineGroup(tree, children: \.children) { n in
                        HStack {
                            Label(n.name, systemImage: n.isFolder ? "folder" : n.hasError ? "exclamationmark.triangle" : "dot.radiowaves.up.forward")
                                .foregroundStyle(n.hasError ? .orange : .primary)
                            Spacer()
                            if n.isLoading { ProgressView().controlSize(.mini) }
                            if n.unreadCount > 0 { Text("\(n.unreadCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        }
                        .tag(Optional(n.path))
                        .contextMenu {
                            Button("Refresh") { app.run { try await store.client.rssRefresh(path: n.path) } }
                            Button("Mark All as Read") { app.run { try await store.client.rssMarkRead(path: n.path); await load() } }
                            if let u = n.url { Button("Copy URL") { copyToPasteboard(u) } }
                            Divider()
                            Button("Delete", role: .destructive) { app.run("Removed \(n.name)") { try await store.client.rssRemove(path: n.path); await load() } }
                        }
                    }
                }
                HStack {
                    TextField("", text: $newFeedURL, prompt: Text("Feed URL")).textFieldStyle(.roundedBorder).onSubmit(addFeed)
                    Button("Add", action: addFeed).disabled(URL(string: newFeedURL)?.scheme == nil)
                    Menu {
                        Button("New Folder") { app.run { try await store.client.rssAddFolder(path: "New Folder \(Int.random(in: 100...999))"); await load() } }
                    } label: { Image(systemName: "folder.badge.plus") }.menuStyle(.button).fixedSize()
                }
                .padding(Space.s)
            }
            .frame(minWidth: 240, idealWidth: 280, maxWidth: 380)

            VStack(spacing: 0) {
                TextField("", text: $articleFilter, prompt: Text("Filter articles")).textFieldStyle(.roundedBorder).padding(Space.s)
                List(articles, id: \.article.id) { entry in
                    HStack(alignment: .top) {
                        Circle().fill(entry.article.isRead ? .clear : Color.accentColor).frame(width: 7, height: 7).padding(.top, 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.article.title).fontWeight(entry.article.isRead ? .regular : .semibold).lineLimit(2)
                            HStack {
                                Text(entry.feed.name)
                                if let d = entry.article.date { Text("·"); Text(Fmt.relative(d)) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let url = entry.article.downloadURL {
                            Button { download(url, entry) } label: { Image(systemName: "arrow.down.circle") }
                                .buttonStyle(.glass).controlSize(.small).help("Download")
                        }
                    }
                    .contextMenu {
                        if let url = entry.article.downloadURL { Button("Download") { download(url, entry) } }
                        if let l = entry.article.link { Button("Open Link") { openWeb(l) } }
                        Button("Mark as Read") { app.run { try await store.client.rssMarkRead(path: entry.feed.path, articleID: entry.article.id); await load() } }
                    }
                }
                .overlay {
                    if feeds.isEmpty {
                        ContentUnavailableView("No Feeds", systemImage: "dot.radiowaves.up.forward", description: Text("Add an RSS feed URL to follow releases and build auto-download rules."))
                    } else if articles.isEmpty { ContentUnavailableView("No Articles", systemImage: "tray") }
                }
            }
        }
    }

    private var rulesPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Rules download matching articles from your feeds automatically.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { editingRule = QBRSSRule(name: "") } label: { Label("New Rule", systemImage: "plus") }.buttonStyle(.glassProminent)
            }
            .padding(Space.m)
            List(rules) { r in
                HStack {
                    Toggle("", isOn: Binding(get: { r.enabled }, set: { v in
                        var n = r; n.enabled = v
                        app.run { try await store.client.rssSetRule(n); await load() }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.body.weight(.medium))
                        HStack(spacing: Space.xxs) {
                            if !r.mustContain.isEmpty { Pill(text: "+ " + r.mustContain, color: .green) }
                            if !r.mustNotContain.isEmpty { Pill(text: "− " + r.mustNotContain, color: .red) }
                            if !r.category.isEmpty { Pill(text: r.category, color: .indigo, symbol: "folder") }
                            Text("\(r.affectedFeeds.count) feed(s)").font(.caption).foregroundStyle(.secondary)
                            if let m = r.lastMatch { Text("· last match \(m)").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    Spacer()
                    Button("Edit") { editingRule = r }.buttonStyle(.glass).controlSize(.small)
                }
                .contextMenu {
                    Button("Edit…") { editingRule = r }
                    Button("Delete", role: .destructive) { app.run("Deleted \(r.name)") { try await store.client.rssRemoveRule(r.name); await load() } }
                }
            }
            .overlay { if rules.isEmpty { ContentUnavailableView("No Rules", systemImage: "wand.and.stars") } }
        }
    }

    private func addFeed() {
        let url = newFeedURL.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { return }
        let name = URL(string: url)?.host() ?? url
        app.run("Feed added") {
            try await store.client.rssAddFeed(url: url, path: name)
            newFeedURL = ""
            try await Task.sleep(for: .seconds(1.5))
            await load()
        }
    }

    private func download(_ url: String, _ entry: (feed: QBRSSNode, article: QBRSSArticle)) {
        app.run("Download added") {
            try await store.client.add(urls: [url], options: QBAddOptions())
            try await store.client.rssMarkRead(path: entry.feed.path, articleID: entry.article.id)
            await load()
        }
    }

    private func load() async {
        async let t = store.client.rssItems()
        async let r = store.client.rssRules()
        tree = (try? await t) ?? tree
        rules = (try? await r) ?? rules
    }
}

private struct RSSRuleEditor: View {
    @State var rule: QBRSSRule
    let feeds: [QBRSSNode]
    let categories: [String]
    let client: QBittorrentClient
    let save: (QBRSSRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: [String: [String]] = [:]
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $name)
                Toggle("Enabled", isOn: $rule.enabled)
                SwiftUI.Section("Matching") {
                    TextField("Must contain", text: $rule.mustContain, prompt: Text("e.g. 2160p | 4K"))
                    TextField("Must not contain", text: $rule.mustNotContain, prompt: Text("e.g. CAM | TS"))
                    Toggle("Use regular expressions", isOn: $rule.useRegex)
                    TextField("Episode filter", text: $rule.episodeFilter, prompt: Text("e.g. 1x2;8-15;20-"))
                    Toggle("Smart episode filter (skip duplicates)", isOn: $rule.smartFilter)
                    Stepper("Ignore matches for \(rule.ignoreDays) day(s) after a match", value: $rule.ignoreDays, in: 0...365)
                }
                SwiftUI.Section("Download") {
                    Picker("Category", selection: $rule.category) {
                        Text("None").tag("")
                        ForEach(categories, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Save path", text: $rule.savePath, prompt: Text("Default"))
                    Picker("Add paused", selection: Binding(get: { rule.addPaused.map { $0 ? 1 : 2 } ?? 0 }, set: { rule.addPaused = $0 == 0 ? nil : $0 == 1 })) {
                        Text("Use global setting").tag(0); Text("Always").tag(1); Text("Never").tag(2)
                    }
                }
                SwiftUI.Section("Apply to feeds") {
                    if feeds.isEmpty { Text("Add a feed first.").foregroundStyle(.secondary) }
                    ForEach(feeds) { f in
                        Toggle(f.name, isOn: Binding(get: { rule.affectedFeeds.contains(f.url ?? "") }, set: { on in
                            guard let u = f.url else { return }
                            if on { rule.affectedFeeds.append(u) } else { rule.affectedFeeds.removeAll { $0 == u } }
                        }))
                    }
                }
                if !preview.isEmpty {
                    SwiftUI.Section("Currently matching") {
                        ForEach(preview.keys.sorted(), id: \.self) { feed in
                            ForEach(preview[feed] ?? [], id: \.self) { Text($0).font(.caption).lineLimit(1) }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Preview Matches") { Task { await previewMatches() } }.disabled(rule.name.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    var r = rule
                    if r.name != trimmed {
                        let old = r.name
                        r = QBRSSRule(name: trimmed, raw: r.raw)
                        if !old.isEmpty { Task { try? await client.rssRemoveRule(old) } }
                    }
                    save(r); dismiss()
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(Space.m)
        }
        .frame(width: 520, height: 640)
        .onAppear { name = rule.name }
    }

    /// qBittorrent previews saved rules only: matches reflect the last saved version of this rule.
    private func previewMatches() async {
        preview = (try? await client.rssMatching(rule: rule.name)) ?? [:]
    }
}

// MARK: - Search engine (qBittorrent plugins)

struct QBSearchView: View {
    let store: TorrentStore
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var plugins: [QBSearchPlugin] = []
    @State private var query = ""
    @State private var plugin = "enabled"
    @State private var category = "all"
    @State private var results: [QBSearchResult] = []
    @State private var running = false
    @State private var searchID: Int?
    @State private var sortOrder = [KeyPathComparator(\QBSearchResult.seeders, order: .reverse)]
    @State private var selection = Set<QBSearchResult.ID>()
    @State private var showPlugins = false
    @State private var installURL = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.xs) {
                TextField("", text: $query, prompt: Text("Search torrents")).textFieldStyle(.roundedBorder).onSubmit(start)
                Picker("Plugin", selection: $plugin) {
                    Text("Enabled plugins").tag("enabled"); Text("All plugins").tag("all")
                    ForEach(plugins.filter(\.enabled)) { Text($0.fullName).tag($0.name) }
                }
                .frame(maxWidth: 160)
                Picker("Category", selection: $category) {
                    Text("All categories").tag("all")
                    ForEach(categories, id: \.id) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: 150)
                if running {
                    Button("Stop") { stop() }
                } else {
                    Button("Search", action: start).buttonStyle(.glassProminent).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || plugins.isEmpty)
                }
                Button { showPlugins = true } label: { Image(systemName: "puzzlepiece.extension") }.help("Manage search plugins")
                Button("Done") { stop(); dismiss() }.keyboardShortcut(.cancelAction).fixedSize()
            }
            .labelsHidden()
            .padding(Space.m)
            Divider()
            Table(results.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { r in Text(r.name).lineLimit(1).help(r.name) }
                TableColumn("Size", value: \.size) { r in Text(r.size > 0 ? r.size.byteString : "—").monospacedDigit() }.width(80)
                TableColumn("Seeders", value: \.seeders) { r in Text(r.seeders >= 0 ? "\(r.seeders)" : "—").monospacedDigit().foregroundStyle(.green) }.width(60)
                TableColumn("Leechers", value: \.leechers) { r in Text(r.leechers >= 0 ? "\(r.leechers)" : "—").monospacedDigit() }.width(60)
                TableColumn("Engine") { (r: QBSearchResult) in Text(r.engine ?? r.siteURL.flatMap { URL(string: $0)?.host() } ?? "") }.width(110)
            }
            .contextMenu(forSelectionType: QBSearchResult.ID.self) { ids in
                Button("Download") { download(ids) }
                if let id = ids.first, let r = results.first(where: { $0.id == id }), let l = r.descrLink { Button("Open Description") { openWeb(l) } }
                if let id = ids.first, let r = results.first(where: { $0.id == id }) { Button("Copy Link") { copyToPasteboard(r.fileURL) } }
            } primaryAction: { download($0) }
            .overlay {
                if plugins.isEmpty {
                    ContentUnavailableView {
                        Label("No Search Plugins", systemImage: "puzzlepiece.extension")
                    } description: {
                        Text("qBittorrent searches through plugins. Install one from a URL (Python must be available on the qBittorrent host).")
                    } actions: { Button("Manage Plugins") { showPlugins = true } }
                } else if results.isEmpty && !running {
                    ContentUnavailableView("Search with qBittorrent's plugins", systemImage: "magnifyingglass")
                }
            }
            HStack {
                if running { ProgressView().controlSize(.small); Text("Searching…") }
                Text("\(results.count) results").foregroundStyle(.secondary)
                Spacer()
                Button("Download \(selection.count)") { download(selection) }.disabled(selection.isEmpty)
            }
            .font(.callout)
            .padding(Space.s)
        }
        .frame(minWidth: 860, minHeight: 560)
        .task { await loadPlugins() }
        .onDisappear { stop() }
        .sheet(isPresented: $showPlugins) { pluginsSheet }
    }

    private var categories: [(id: String, name: String)] {
        var seen = Set<String>()
        return plugins.filter(\.enabled).flatMap(\.categories).filter { seen.insert($0.id).inserted && $0.id != "all" }
    }

    private var pluginsSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Search Plugins").font(.title3.bold())
                Spacer()
                Button("Check for Updates") { app.run("Plugins updated") { try await store.client.updateSearchPlugins(); await loadPlugins() } }
                Button("Done") { showPlugins = false }.keyboardShortcut(.cancelAction)
            }
            .padding(Space.m)
            List(plugins) { p in
                HStack {
                    Toggle("", isOn: Binding(get: { p.enabled }, set: { v in app.run { try await store.client.enableSearchPlugins([p.name], v); await loadPlugins() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    VStack(alignment: .leading) {
                        Text(p.fullName)
                        Text("\(p.version) · \(URL(string: p.url)?.host() ?? p.url)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Uninstall", role: .destructive) { app.run("Uninstalled \(p.fullName)") { try await store.client.uninstallSearchPlugins([p.name]); await loadPlugins() } }
                        .controlSize(.small)
                }
            }
            HStack {
                TextField("", text: $installURL, prompt: Text("Plugin URL (.py)")).textFieldStyle(.roundedBorder)
                Button("Install") {
                    let u = installURL
                    app.run("Installing plugin…") {
                        try await store.client.installSearchPlugins([u]); installURL = ""
                        try await Task.sleep(for: .seconds(2)); await loadPlugins()
                    }
                }
                .disabled(URL(string: installURL)?.scheme == nil)
                Link("Browse unofficial plugins", destination: URL(string: "https://github.com/qbittorrent/search-plugins/wiki/Unofficial-search-plugins")!)
            }
            .padding(Space.m)
        }
        .frame(width: 600, height: 460)
    }

    private func loadPlugins() async { plugins = (try? await store.client.searchPlugins()) ?? [] }

    private func start() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        stop()
        results = []
        running = true
        Task {
            do {
                let id = try await store.client.searchStart(q, plugins: [plugin], category: category)
                searchID = id
                while !Task.isCancelled, searchID == id {
                    let page = try await store.client.searchResults(id)
                    withAnimation(Motion.smooth) { results = page.results }
                    if !page.running { break }
                    try await Task.sleep(for: .seconds(1))
                }
            } catch { app.flash(error.localizedDescription, .error) }
            running = false
        }
    }

    private func stop() {
        guard let id = searchID else { return }
        searchID = nil
        running = false
        Task { try? await store.client.searchStop(id); try? await store.client.searchDelete(id) }
    }

    private func download(_ ids: Set<QBSearchResult.ID>) {
        let urls = results.filter { ids.contains($0.id) }.map(\.fileURL)
        guard !urls.isEmpty else { return }
        app.run("Added \(urls.count) torrent(s)") { try await store.client.add(urls: urls, options: QBAddOptions()) }
    }
}

// MARK: - Torrent creator

struct TorrentCreatorSheet: View {
    let store: TorrentStore
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var spec = QBTorrentCreation(sourcePath: "")
    @State private var trackers = ""
    @State private var seeds = ""
    @State private var task: QBCreatorTask?
    @State private var working = false

    private static let pieceSizes = [0, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                SwiftUI.Section {
                    TextField("Source path", text: $spec.sourcePath, prompt: Text("Path on the qBittorrent host, e.g. /downloads/MyFolder"))
                } footer: { Text("The file or folder must exist on the machine running qBittorrent.").font(.caption).foregroundStyle(.secondary) }
                SwiftUI.Section("Settings") {
                    Picker("Format", selection: $spec.format) { Text("Hybrid (v1 + v2)").tag("hybrid"); Text("v1").tag("v1"); Text("v2").tag("v2") }
                    Picker("Piece size", selection: $spec.pieceSize) {
                        ForEach(Self.pieceSizes, id: \.self) { k in Text(k == 0 ? "Automatic" : Int64(k * 1024).byteString).tag(k * 1024) }
                    }
                    Toggle("Private torrent (no DHT/PEX)", isOn: $spec.isPrivate)
                    Toggle("Start seeding immediately", isOn: $spec.startSeeding)
                }
                SwiftUI.Section("Trackers (one per line, blank line between tiers)") {
                    TextEditor(text: $trackers).font(.callout.monospaced()).frame(height: 70)
                }
                SwiftUI.Section("Web seeds (one per line)") {
                    TextEditor(text: $seeds).font(.callout.monospaced()).frame(height: 44)
                }
                SwiftUI.Section {
                    TextField("Comment", text: $spec.comment)
                    TextField("Source", text: $spec.source, prompt: Text("Optional, used by some private trackers"))
                }
                if let task {
                    SwiftUI.Section("Progress") {
                        HStack {
                            ProgressView(value: task.progress).tint(task.status == "Failed" ? .red : .accentColor)
                            Text(task.status).font(.caption).foregroundStyle(.secondary)
                        }
                        if let e = task.errorMessage, !e.isEmpty { Text(e).foregroundStyle(.red).font(.callout) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if task?.status == "Finished" {
                    Button("Save .torrent…") { save() }.buttonStyle(.glassProminent)
                } else {
                    Button("Create") { create() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                        .disabled(working || spec.sourcePath.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(Space.m)
        }
        .frame(width: 540, height: 640)
    }

    private func create() {
        var s = spec
        s.trackers = trackers.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        while s.trackers.last == "" { s.trackers.removeLast() }
        s.urlSeeds = seeds.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        working = true
        Task {
            do {
                let id = try await store.client.createTorrent(s)
                while !Task.isCancelled {
                    task = try await store.client.creatorTasks(id).first
                    if task?.status == "Finished" || task?.status == "Failed" { break }
                    try await Task.sleep(for: .milliseconds(400))
                }
                if task?.status == "Finished" { app.flash("Torrent created") }
            } catch {
                app.flash(error.localizedDescription.contains("404") ? "The torrent creator needs qBittorrent 5.0 or later." : error.localizedDescription, .error)
            }
            working = false
        }
    }

    private func save() {
        guard let id = task?.id else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        panel.nameFieldStringValue = (URL(fileURLWithPath: spec.sourcePath).lastPathComponent.isEmpty ? "New" : URL(fileURLWithPath: spec.sourcePath).lastPathComponent) + ".torrent"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        app.run("Saved \(url.lastPathComponent)") {
            try await store.client.createdTorrentFile(id).write(to: url)
            try? await store.client.deleteCreatorTask(id)
            dismiss()
        }
    }
}
