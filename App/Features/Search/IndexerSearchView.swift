import SwiftUI
import PilothouseKit
import PilothouseUI

struct IndexerSearchView: View {
    let store: ProwlarrStore
    @Environment(AppModel.self) private var app
    @AppStorage(Prefs.searchDefaultType) private var type = ProwlarrSearchType.search
    @State private var query = ""
    @State private var results: [ProwlarrSearchResult] = []
    @State private var state: LoadState = .idle
    @State private var selectedIndexers = Set<Int>()
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\ProwlarrSearchResult.seedersValue, order: .reverse)]
    @State private var filter = ""
    @State private var lastQuery = ""
    @State private var searchTask: Task<Void, Never>?

    private var rows: [ProwlarrSearchResult] {
        results.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) }.sorted(using: sortOrder)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Group {
                if state.isLoading {
                    LoadingView(label: "Searching \(selectedIndexers.isEmpty ? "all" : "\(selectedIndexers.count)") indexers…")
                } else if let e = state.error {
                    ErrorView(message: e) { runSearch() }
                } else if results.isEmpty {
                    ContentUnavailableView(lastQuery.isEmpty ? "Search Your Indexers" : "No Results",
                                           systemImage: "magnifyingglass",
                                           description: Text(lastQuery.isEmpty ? "Results come from every indexer configured in Prowlarr." : "Nothing found for “\(lastQuery)”."))
                } else {
                    table
                }
            }
            .frame(maxHeight: .infinity)
        }
        .navigationTitle("Search")
        .navigationSubtitle(results.isEmpty ? "Prowlarr" : "\(rows.count) results")
        .task { if store.indexers.isEmpty { await store.load() } }
        .toolbar {
            ToolbarItemGroup {
                Button { grabSelected() } label: { Label("Grab with Prowlarr", systemImage: "arrow.down.circle") }
                    .disabled(selection.isEmpty)
                if app.isConfigured(.qbittorrent) {
                    Menu {
                        Button("No Category") { sendToQB(category: nil) }
                        ForEach(app.torrents?.categories ?? []) { c in Button(c.name) { sendToQB(category: c.name) } }
                    } label: { Label("Send to qBittorrent", systemImage: "arrow.up.arrow.down.circle") }
                    .disabled(selection.isEmpty)
                }
            }
        }
    }

    private var searchBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search all indexers", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .onSubmit { runSearch() }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .glassEffect(.regular, in: .capsule)
                Picker("Type", selection: $type) {
                    ForEach(ProwlarrSearchType.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
                Menu {
                    Button("All Indexers") { selectedIndexers = [] }
                    Divider()
                    ForEach(store.indexers.filter(\.enable)) { i in
                        Toggle(i.displayName, isOn: Binding(get: { selectedIndexers.contains(i.id) }, set: { on in
                            if on { selectedIndexers.insert(i.id) } else { selectedIndexers.remove(i.id) }
                        }))
                    }
                } label: {
                    Label(selectedIndexers.isEmpty ? "All Indexers" : "\(selectedIndexers.count) Indexers", systemImage: "list.bullet.rectangle")
                }
                .menuStyle(.button).buttonStyle(.glass).fixedSize()
                Button("Search") { runSearch() }
                    .buttonStyle(.glassProminent)
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
        }
    }

    private var table: some View {
        VStack(spacing: 0) {
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("") { (r: ProwlarrSearchResult) in
                    Image(systemName: r.isTorrent ? "arrow.down.doc" : "newspaper").foregroundStyle(r.isTorrent ? .green : .blue)
                }
                .width(22)
                TableColumn("Age", value: \ProwlarrSearchResult.ageValue) { r in Text(Fmt.age(hours: r.ageHours)).monospacedDigit() }.width(50)
                TableColumn("Title", value: \ProwlarrSearchResult.title) { r in Text(r.title).lineLimit(2).help(r.title) }.width(min: 280, ideal: 480)
                TableColumn("Indexer", value: \ProwlarrSearchResult.indexerValue) { r in Text(r.indexer ?? "") }.width(min: 70, ideal: 100)
                TableColumn("Size", value: \ProwlarrSearchResult.sizeValue) { r in Text(Fmt.bytes(r.size)).monospacedDigit() }.width(75)
                TableColumn("Grabs", value: \ProwlarrSearchResult.grabsValue) { r in Text(r.grabs.map(String.init) ?? "").monospacedDigit() }.width(50)
                TableColumn("Peers", value: \ProwlarrSearchResult.seedersValue) { r in
                    if r.isTorrent {
                        Text("\(r.seeders ?? 0)/\(r.leechers ?? 0)").monospacedDigit()
                            .foregroundStyle((r.seeders ?? 0) > 10 ? .green : (r.seeders ?? 0) > 0 ? .orange : .red)
                    }
                }
                .width(65)
                TableColumn("Categories") { (r: ProwlarrSearchResult) in Text(r.categoryNames).lineLimit(1).foregroundStyle(.secondary) }.width(min: 80, ideal: 140)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                let items = results.filter { ids.contains($0.id) }
                Button("Grab with Prowlarr") { grab(items) }
                if app.isConfigured(.qbittorrent) {
                    Menu("Send to qBittorrent") {
                        Button("No Category") { send(items, category: nil) }
                        ForEach(app.torrents?.categories ?? []) { c in Button(c.name) { send(items, category: c.name) } }
                    }
                }
                Divider()
                if let r = items.first {
                    if let m = r.magnetUrl ?? r.downloadUrl { Button("Copy Link") { copyToPasteboard(m) } }
                    if let i = r.infoUrl, let u = URL(string: i) { Link("Open Indexer Page", destination: u) }
                    Button("Copy Title") { copyToPasteboard(r.title) }
                }
            } primaryAction: { ids in
                grab(results.filter { ids.contains($0.id) })
            }
            HStack {
                TextField("Filter results", text: $filter).textFieldStyle(.roundedBorder).frame(width: 240)
                Spacer()
                Text("Double-click to grab with Prowlarr").font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
        }
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searchTask?.cancel()
        lastQuery = q
        state = .loading
        selection = []
        let t = type, ids = Array(selectedIndexers)
        searchTask = Task {
            do {
                let r = try await store.client.search(query: q, type: t, indexerIds: ids, categories: t.defaultCategories, limit: 100)
                if !Task.isCancelled { results = r; state = .loaded }
            } catch {
                if !Task.isCancelled { state = .failed(error.localizedDescription) }
            }
        }
    }

    private func grabSelected() { grab(results.filter { selection.contains($0.id) }) }

    private func grab(_ items: [ProwlarrSearchResult]) {
        for r in items {
            app.run("Grabbed “\(r.title)”") { try await store.client.grab(r) }
        }
    }

    private func sendToQB(category: String?) { send(results.filter { selection.contains($0.id) }, category: category) }

    private func send(_ items: [ProwlarrSearchResult], category: String?) {
        guard let qb = app.torrents else { return }
        let urls = items.compactMap { $0.magnetUrl ?? $0.downloadUrl }
        guard !urls.isEmpty else { app.flash("These results have no download link.", .error); return }
        var o = QBAddOptions()
        o.category = category
        qb.perform("Sent \(urls.count) to qBittorrent") { try await $0.add(urls: urls, options: o) }
    }
}

nonisolated extension ProwlarrSearchResult {
    var seedersValue: Int { seeders ?? -1 }
    var sizeValue: Int64 { size ?? 0 }
    var ageValue: Double { ageMinutes ?? 0 }
    var grabsValue: Int { grabs ?? 0 }
    var indexerValue: String { indexer ?? "" }
}
