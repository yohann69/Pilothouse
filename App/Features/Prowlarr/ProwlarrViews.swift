import SwiftUI
import Charts
import PilothouseKit
import PilothouseUI

/// Full Prowlarr management: indexers (add / edit / delete / clone / bulk), stats, history,
/// proxies, applications, download clients, app profiles, connections and tags.
struct IndexersView: View {
    let store: ProwlarrStore
    @Environment(AppModel.self) private var app
    @SceneStorage("prowlarr.tab") private var tab: Tab = .indexers

    enum Tab: String, CaseIterable, Identifiable {
        case indexers, stats, history, proxies, apps, clients, profiles, connections, tags
        var id: String { rawValue }
        var title: String {
            switch self {
            case .indexers: String(localized: "Indexers")
            case .stats: String(localized: "Stats")
            case .history: String(localized: "History")
            case .proxies: String(localized: "Proxies")
            case .apps: String(localized: "Apps")
            case .clients: String(localized: "Download Clients")
            case .profiles: String(localized: "Sync Profiles")
            case .connections: String(localized: "Connections")
            case .tags: String(localized: "Tags")
            }
        }
        var symbol: String {
            switch self {
            case .indexers: "list.bullet.rectangle"
            case .stats: "chart.bar.xaxis"
            case .history: "clock.arrow.circlepath"
            case .proxies: "network.badge.shield.half.filled"
            case .apps: "app.connected.to.app.below.fill"
            case .clients: "arrow.down.circle"
            case .profiles: "slider.horizontal.3"
            case .connections: "bell.badge"
            case .tags: "tag"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: Space.xs) {
                    HStack(spacing: Space.xs) {
                        ForEach(Tab.allCases) { t in
                            GlassChip(t.title, symbol: t.symbol, selected: tab == t) { withAnimation(Motion.snappy) { tab = t } }
                        }
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, Space.xs)
                }
            }
            Group {
                switch tab {
                case .indexers: ProwlarrIndexerTable(store: store)
                case .stats: ProwlarrStatsView(store: store)
                case .history: ProwlarrHistoryView(store: store)
                case .proxies: ProviderListView(client: store.client, resource: .indexerProxy)
                case .apps: ProviderListView(client: store.client, resource: .application)
                case .clients: ProviderListView(client: store.client, resource: .downloadClient)
                case .profiles: AppProfilesView(client: store.client)
                case .connections: ProviderListView(client: store.client, resource: .notification)
                case .tags: TagManagerView(client: store.client)
                }
            }
            .id(tab)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Indexers")
        .navigationSubtitle("\(store.indexers.filter(\.enable).count) of \(store.indexers.count) enabled")
        .toolbar {
            ToolbarItemGroup {
                Button { app.run("App sync started") { try await store.client.syncApplications() } } label: {
                    Label("Sync Apps", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("Push indexers to Radarr, Sonarr, Lidarr…")
                Button { Task { await store.load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .task { await store.load() }
        .focusedSceneValue(\.refreshAction) { Task { await store.load() } }
    }
}

// MARK: - Indexers

struct ProwlarrIndexerTable: View {
    let store: ProwlarrStore
    @Environment(AppModel.self) private var app
    @State private var selection = Set<Int>()
    @State private var testing = Set<Int>()
    @State private var editing: ProviderListView.EditTarget?
    @State private var showCatalog = false
    @State private var confirmDelete: [Int]?
    @State private var filter = ""
    @State private var tags: [ArrTag] = []
    @State private var profiles: [ArrAppProfile] = []

    private var rows: [ProwlarrIndexer] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? store.indexers : store.indexers.filter { $0.displayName.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.xs) {
                TextField("", text: $filter, prompt: Text("Filter indexers")).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Spacer()
                if !selection.isEmpty {
                    Text("\(selection.count) selected").font(.callout).foregroundStyle(.secondary)
                    Menu("Bulk Edit") {
                        Button("Enable") { bulk(enable: true) }
                        Button("Disable") { bulk(enable: false) }
                        Menu("Priority") { ForEach([1, 5, 10, 25, 40, 50], id: \.self) { p in Button("\(p)") { bulk(priority: p) } } }
                        if !profiles.isEmpty {
                            Menu("Sync Profile") { ForEach(profiles) { p in Button(p.name) { bulk(profile: p.id) } } }
                        }
                        if !tags.isEmpty {
                            Menu("Add Tag") { ForEach(tags) { t in Button(t.label) { bulk(tags: [t.id], apply: "add") } } }
                            Menu("Remove Tag") { ForEach(tags) { t in Button(t.label) { bulk(tags: [t.id], apply: "remove") } } }
                        }
                        Divider()
                        Button("Test Selected") { for id in selection { if let i = store.indexers.first(where: { $0.id == id }) { test(i) } } }
                    }
                    .fixedSize()
                    Button("Delete…", role: .destructive) { confirmDelete = Array(selection) }
                }
                Button { app.run("All indexers tested") { _ = try await store.client.testAllIndexers(); await store.load() } } label: {
                    Label("Test All", systemImage: "checkmark.shield")
                }
                Button { showCatalog = true } label: { Label("Add Indexer", systemImage: "plus") }.buttonStyle(.glassProminent)
            }
            .padding(Space.m)
            StateSwitch(state: store.state, isEmpty: store.indexers.isEmpty, retry: { Task { await store.load() } }) {
                table
            }
        }
        .task {
            tags = (try? await store.client.tags()) ?? []
            profiles = (try? await store.client.appProfiles()) ?? []
        }
        .sheet(isPresented: $showCatalog) {
            ProviderCatalogSheet(client: store.client, resource: .indexer) { template in
                showCatalog = false
                Task { try? await Task.sleep(for: .milliseconds(250)); editing = .init(provider: template, isNew: true) }
            }
        }
        .sheet(item: $editing) { t in
            ProviderEditorSheet(client: store.client, resource: .indexer, provider: t.provider, isNew: t.isNew, tags: tags) {
                Task { await store.load(); tags = (try? await store.client.tags()) ?? tags }
            }
        }
        .confirmationDialog("Delete \(confirmDelete?.count ?? 0) indexer(s)?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                let ids = confirmDelete ?? []
                selection = []
                app.deleteProviders(store.client, .indexer, ids: ids) { await store.load() }
            }
        } message: { Text("Linked apps lose these indexers on the next sync.") }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            TableColumn("On") { (i: ProwlarrIndexer) in
                Toggle("", isOn: Binding(get: { i.enable }, set: { v in
                    app.run(v ? "Enabled \(i.displayName)" : "Disabled \(i.displayName)") { try await store.client.setIndexer(id: i.id, enabled: v); await store.load() }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(.green)
            }
            .width(44)
            TableColumn("Name") { (i: ProwlarrIndexer) in
                HStack {
                    StatusDot(color: statusColor(i))
                    Text(i.displayName)
                }
                .help(statusHelp(i))
            }
            .width(min: 140, ideal: 200)
            TableColumn("Protocol") { (i: ProwlarrIndexer) in Text((i.protocol ?? "").capitalized) }.width(70)
            TableColumn("Privacy") { (i: ProwlarrIndexer) in Pill(text: (i.privacy ?? "").capitalized, color: i.privacy == "private" ? .purple : i.privacy == "public" ? .green : .orange) }.width(90)
            TableColumn("Priority") { (i: ProwlarrIndexer) in Text("\(i.priority ?? 25)").monospacedDigit() }.width(55)
            TableColumn("Queries") { (i: ProwlarrIndexer) in Text("\(store.stats[i.id]?.numberOfQueries ?? 0)").monospacedDigit() }.width(60)
            TableColumn("Grabs") { (i: ProwlarrIndexer) in Text("\(store.stats[i.id]?.numberOfGrabs ?? 0)").monospacedDigit() }.width(50)
            TableColumn("Failures") { (i: ProwlarrIndexer) in
                let f = (store.stats[i.id]?.numberOfFailedQueries ?? 0) + (store.stats[i.id]?.numberOfFailedGrabs ?? 0)
                Text("\(f)").monospacedDigit().foregroundStyle(f > 0 ? .orange : .secondary)
            }
            .width(60)
            TableColumn("Avg Response") { (i: ProwlarrIndexer) in Text("\(store.stats[i.id]?.averageResponseTime ?? 0) ms").monospacedDigit() }.width(90)
            TableColumn("") { (i: ProwlarrIndexer) in
                HStack(spacing: 4) {
                    if testing.contains(i.id) { ProgressView().controlSize(.small) } else {
                        Button("Test") { test(i) }.buttonStyle(.glass).controlSize(.small)
                    }
                    Button("Edit") { edit(i.id) }.buttonStyle(.glass).controlSize(.small)
                }
            }
            .width(110)
        }
        .contextMenu(forSelectionType: Int.self) { ids in
            if ids.count == 1, let id = ids.first, let i = store.indexers.first(where: { $0.id == id }) {
                Button("Edit…") { edit(id) }
                Button("Test") { test(i) }
                Button("Clone…") { clone(id) }
                Button(i.enable ? "Disable" : "Enable") { app.run { try await store.client.setIndexer(id: id, enabled: !i.enable); await store.load() } }
                Menu("Priority") {
                    ForEach([1, 5, 10, 25, 40, 50], id: \.self) { p in
                        Button("\(p)") { app.run("Priority set") { try await store.client.setIndexerPriority(id: id, priority: p); await store.load() } }
                    }
                }
                if let u = i.indexerUrls?.first { Button("Open Site") { openWeb(u) } }
                Divider()
                Button("Delete…", role: .destructive) { confirmDelete = [id] }
            } else if !ids.isEmpty {
                Button("Enable") { selection = ids; bulk(enable: true) }
                Button("Disable") { selection = ids; bulk(enable: false) }
                Button("Delete \(ids.count)…", role: .destructive) { confirmDelete = Array(ids) }
            }
        } primaryAction: { ids in
            if let id = ids.first { edit(id) }
        }
    }

    private func statusColor(_ i: ProwlarrIndexer) -> Color {
        if let t = store.statuses[i.id]?.disabledTill, t > .now { return .red }
        return i.enable ? .green : .gray
    }

    private func statusHelp(_ i: ProwlarrIndexer) -> String {
        if let t = store.statuses[i.id]?.disabledTill, t > .now {
            return "Disabled after failures until \(t.formatted(date: .omitted, time: .shortened)). Test it to re-enable now."
        }
        return i.description ?? ""
    }

    private func provider(_ id: Int) async throws -> ArrProvider {
        ArrProvider(raw: try await store.client.raw("indexer/\(id)"))
    }

    private func edit(_ id: Int) {
        app.run { editing = .init(provider: try await provider(id), isNew: false) }
    }

    private func clone(_ id: Int) {
        app.run {
            var p = try await provider(id)
            p.raw["id"] = nil
            p.name = p.name + " (copy)"
            editing = .init(provider: p, isNew: true)
        }
    }

    private func bulk(enable: Bool? = nil, priority: Int? = nil, profile: Int? = nil, tags: [Int]? = nil, apply: String = "add") {
        let ids = Array(selection)
        app.run("Updated \(ids.count) indexer(s)") {
            try await store.client.bulkEdit(.indexer, ids: ids, enable: enable, priority: priority, appProfileID: profile, tags: tags, applyTags: apply)
            await store.load()
        }
    }

    private func test(_ i: ProwlarrIndexer) {
        testing.insert(i.id)
        Task {
            do {
                try await store.client.testIndexer(id: i.id)
                app.flash("\(i.displayName) is working")
                await store.load()
            } catch {
                app.flash("\(i.displayName): \(error.localizedDescription)", .error)
            }
            testing.remove(i.id)
        }
    }
}

// MARK: - Stats

struct ProwlarrStatsView: View {
    let store: ProwlarrStore
    @State private var range = 30
    @State private var stats: [ProwlarrIndexerStat] = []
    @State private var loading = true
    @State private var metric: Metric = .queries

    enum Metric: String, CaseIterable, Identifiable {
        case queries = "Queries", grabs = "Grabs", response = "Response Time", failures = "Failures"
        var id: String { rawValue }
    }

    private func value(_ s: ProwlarrIndexerStat) -> Int {
        switch metric {
        case .queries: s.numberOfQueries ?? 0
        case .grabs: s.numberOfGrabs ?? 0
        case .response: s.averageResponseTime ?? 0
        case .failures: (s.numberOfFailedQueries ?? 0) + (s.numberOfFailedGrabs ?? 0) + (s.numberOfFailedRssQueries ?? 0)
        }
    }

    private var sorted: [ProwlarrIndexerStat] { stats.filter { value($0) > 0 }.sorted { value($0) > value($1) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                HStack {
                    Picker("Period", selection: $range) {
                        Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90); Text("All time").tag(0)
                    }
                    .pickerStyle(.segmented).fixedSize()
                    Spacer()
                    Picker("Metric", selection: $metric) { ForEach(Metric.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).fixedSize()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Space.s)], spacing: Space.s) {
                    StatTile(title: "Queries", value: "\(stats.reduce(0) { $0 + ($1.numberOfQueries ?? 0) })", symbol: "magnifyingglass", tint: .blue)
                    StatTile(title: "Grabs", value: "\(stats.reduce(0) { $0 + ($1.numberOfGrabs ?? 0) })", symbol: "arrow.down.circle", tint: .green)
                    StatTile(title: "RSS", value: "\(stats.reduce(0) { $0 + ($1.numberOfRssQueries ?? 0) })", symbol: "dot.radiowaves.up.forward", tint: .orange)
                    StatTile(title: "Failures", value: "\(stats.reduce(0) { $0 + ($1.numberOfFailedQueries ?? 0) + ($1.numberOfFailedGrabs ?? 0) })", symbol: "exclamationmark.triangle", tint: .red)
                }
                VStack(alignment: .leading, spacing: Space.s) {
                    Text(metric.rawValue + " by indexer").font(.headline)
                    if sorted.isEmpty {
                        ContentUnavailableView(loading ? "Loading…" : "No data for this period", systemImage: "chart.bar")
                            .frame(height: 220)
                    } else {
                        Chart(sorted) { s in
                            BarMark(x: .value(metric.rawValue, value(s)), y: .value("Indexer", s.indexerName ?? "#\(s.indexerId)"), height: .fixed(16))
                                .foregroundStyle(by: .value("Indexer", s.indexerName ?? ""))
                                .annotation(position: .trailing) {
                                    Text(metric == .response ? "\(value(s)) ms" : "\(value(s))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                .cornerRadius(4)
                        }
                        .chartLegend(.hidden)
                        .frame(height: CGFloat(sorted.count) * 34 + 30)
                        .animation(Motion.smooth, value: metric)
                    }
                }
                .padding(Space.l)
                .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
            }
            .padding(Space.l)
        }
        .task(id: range) {
            loading = true
            let to = Date.now
            let from = range == 0 ? Date(timeIntervalSince1970: 0) : to.addingTimeInterval(-Double(range) * 86_400)
            stats = (try? await store.client.indexerStats(from: from, to: to).indexers) ?? []
            loading = false
        }
    }
}

// MARK: - History

struct ProwlarrHistoryView: View {
    let store: ProwlarrStore
    @State private var records: [ProwlarrHistoryRecord] = []
    @State private var page = 1
    @State private var total = 0
    @State private var filter = "all"

    private var rows: [ProwlarrHistoryRecord] {
        switch filter {
        case "grabs": records.filter { $0.eventType == "releaseGrabbed" }
        case "failed": records.filter { $0.successful == false }
        case "queries": records.filter { $0.eventType == "indexerQuery" || $0.eventType == "indexerRss" }
        default: records
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $filter) {
                    Text("All").tag("all"); Text("Grabs").tag("grabs"); Text("Queries").tag("queries"); Text("Failures").tag("failed")
                }
                .pickerStyle(.segmented).fixedSize()
                Spacer()
                Text("\(records.count) of \(total)").font(.caption).foregroundStyle(.secondary)
            }
            .padding(Space.m)
            List {
                ForEach(rows) { h in
                    HStack {
                        Image(systemName: h.successful == false ? "xmark.circle.fill" : h.eventType == "releaseGrabbed" ? "arrow.down.circle.fill" : "magnifyingglass.circle")
                            .foregroundStyle(h.successful == false ? .red : h.eventType == "releaseGrabbed" ? .green : .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.value("grabTitle") ?? h.value("query") ?? h.eventType ?? "").lineLimit(1)
                            Text("\(store.indexers.first { $0.id == h.indexerId }?.displayName ?? "") · \(h.value("source") ?? "") · \(h.value("queryType") ?? h.eventType ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let ms = h.value("elapsedTime") { Text("\(ms) ms").font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                        Text(Fmt.relative(h.date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if records.count < total {
                    Button("Load More") { Task { await load(page + 1) } }.frame(maxWidth: .infinity)
                }
            }
            .overlay { if records.isEmpty { ContentUnavailableView("No History", systemImage: "clock") } }
        }
        .task { await load(1) }
    }

    private func load(_ p: Int) async {
        guard let res = try? await store.client.history(page: p, pageSize: 100) else { return }
        page = p
        total = res.totalRecords
        if p == 1 { records = res.records } else { records += res.records }
    }
}

// MARK: - App profiles

struct AppProfilesView: View {
    let client: ProwlarrClient
    @Environment(AppModel.self) private var app
    @State private var profiles: [ArrAppProfile] = []
    @State private var editing: ArrAppProfile?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Sync profiles control which searches apps may run through Prowlarr.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button {
                    editing = ArrAppProfile(id: 0, name: "", enableRss: true, enableAutomaticSearch: true, enableInteractiveSearch: true, minimumSeeders: 1)
                } label: { Label("Add Profile", systemImage: "plus") }
                    .buttonStyle(.glassProminent)
            }
            .padding(Space.m)
            List(profiles) { p in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.name).font(.body.weight(.medium))
                        HStack(spacing: Space.xxs) {
                            if p.enableRss { Pill(text: "RSS", color: .orange) }
                            if p.enableAutomaticSearch { Pill(text: "Automatic", color: .blue) }
                            if p.enableInteractiveSearch { Pill(text: "Interactive", color: .purple) }
                            Text("Min. \(p.minimumSeeders) seeders").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Edit") { editing = p }.buttonStyle(.glass).controlSize(.small)
                }
                .padding(.vertical, 3)
                .contextMenu {
                    Button("Edit…") { editing = p }
                    Button("Delete", role: .destructive) { app.run("Deleted \(p.name)") { try await client.deleteAppProfile(id: p.id); await load() } }
                }
            }
        }
        .task { await load() }
        .sheet(item: $editing) { p in
            AppProfileEditor(profile: p) { saved in
                app.run("Saved \(saved.name)") { try await client.saveAppProfile(saved); await load() }
            }
        }
    }

    private func load() async { profiles = (try? await client.appProfiles()) ?? [] }
}

private struct AppProfileEditor: View {
    @State var profile: ArrAppProfile
    let save: (ArrAppProfile) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Name", text: $profile.name)
            Toggle("Enable RSS", isOn: $profile.enableRss)
            Toggle("Enable automatic search", isOn: $profile.enableAutomaticSearch)
            Toggle("Enable interactive search", isOn: $profile.enableInteractiveSearch)
            Stepper("Minimum seeders: \(profile.minimumSeeders)", value: $profile.minimumSeeders, in: 0...100)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(profile); dismiss() }.disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

// MARK: - Tags (shared by every *arr)

struct TagManagerView: View {
    let client: ArrClient
    @Environment(AppModel.self) private var app
    @State private var tags: [ArrTag] = []
    @State private var usage: [Int: Int] = [:]
    @State private var newTag = ""
    @State private var renaming: ArrTag?
    @State private var renameText = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("", text: $newTag, prompt: Text("New tag")).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    .onSubmit(add)
                Button("Add", action: add).buttonStyle(.glassProminent).disabled(newTag.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
                Text("Tags scope indexers, proxies and apps to each other.").font(.callout).foregroundStyle(.secondary)
            }
            .padding(Space.m)
            List(tags) { t in
                HStack {
                    Image(systemName: "tag.fill").foregroundStyle(.tint)
                    Text(t.label)
                    Spacer()
                    let n = usage[t.id] ?? 0
                    Text(n == 0 ? "Unused" : "Used by \(n)").font(.caption).foregroundStyle(n == 0 ? .orange : .secondary)
                }
                .contextMenu {
                    Button("Rename…") { renameText = t.label; renaming = t }
                    Button("Delete", role: .destructive) { app.run("Deleted tag \(t.label)") { try await client.deleteTag(id: t.id); await load() } }
                }
            }
            .overlay { if tags.isEmpty { ContentUnavailableView("No Tags", systemImage: "tag") } }
        }
        .task { await load() }
        .alert("Rename Tag", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Label", text: $renameText)
            Button("Rename") {
                guard var t = renaming else { return }
                t.label = renameText.lowercased()
                app.run("Renamed") { try await client.renameTag(t); await load() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func add() {
        let l = newTag.trimmingCharacters(in: .whitespaces).lowercased()
        guard !l.isEmpty else { return }
        app.run("Created tag \(l)") { _ = try await client.createTag(l); newTag = ""; await load() }
    }

    private func load() async {
        tags = ((try? await client.tags()) ?? []).sorted { $0.label < $1.label }
        if let details = try? await client.tagDetails(), let list = details.arrayValue {
            var u: [Int: Int] = [:]
            for d in list {
                guard let id = d["id"]?.intValue, let obj = d.objectValue else { continue }
                u[id] = obj.values.reduce(0) { $0 + ($1.arrayValue?.count ?? 0) }
            }
            usage = u
        }
    }
}
