import SwiftUI
import PilothouseKit
import PilothouseUI

enum SeriesFilter: String, CaseIterable, Identifiable {
    case all, monitored, unmonitored, continuing, ended, missing, complete
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: String(localized: "All Series")
        case .monitored: String(localized: "Monitored")
        case .unmonitored: String(localized: "Unmonitored")
        case .continuing: String(localized: "Continuing")
        case .ended: String(localized: "Ended")
        case .missing: String(localized: "Missing Episodes")
        case .complete: String(localized: "Complete")
        }
    }
    func matches(_ s: SonarrSeries) -> Bool {
        let have = s.statistics?.episodeFileCount ?? 0, total = s.statistics?.episodeCount ?? 0
        switch self {
        case .all: return true
        case .monitored: return s.monitored == true
        case .unmonitored: return s.monitored == false
        case .continuing: return s.isContinuing
        case .ended: return !s.isContinuing
        case .missing: return have < total
        case .complete: return total > 0 && have >= total
        }
    }
}

enum SeriesSort: String, CaseIterable, Identifiable {
    case title, year, added, nextAiring, previousAiring, size, episodes, network
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: String(localized: "Title")
        case .year: String(localized: "Year")
        case .added: String(localized: "Date Added")
        case .nextAiring: String(localized: "Next Airing")
        case .previousAiring: String(localized: "Previous Airing")
        case .size: String(localized: "Size on Disk")
        case .episodes: String(localized: "Episode Progress")
        case .network: String(localized: "Network")
        }
    }
}

struct SeriesRoute: Hashable {
    let id: Int
    var instance: UUID? = nil
}

struct SeriesListView: View {
    @Bindable var store: SonarrStore
    @Environment(AppModel.self) private var app
    @AppStorage(Prefs.seriesLayout) private var layout = LibraryLayout.grid
    @AppStorage(Prefs.seriesSort) private var sort = SeriesSort.title
    @AppStorage(Prefs.seriesSortAsc) private var ascending = true
    @AppStorage(Prefs.seriesFilter) private var filter = SeriesFilter.all
    @AppStorage(Prefs.posterSize) private var posterSize = PosterSize.medium
    @State private var search = ""
    @State private var showAdd = false
    @State private var deleting: SonarrSeries?
    @State private var tableSelection = Set<SonarrSeries.ID>()
    @State private var bulkEdit: BulkIDs?
    @State private var bulkDelete: BulkIDs?
    @State private var seasonPass: BulkIDs?

    private var list: [SonarrSeries] {
        let q = search.trimmingCharacters(in: .whitespaces)
        var l = store.series.filter { filter.matches($0) }
        if !q.isEmpty { l = l.filter { $0.title.localizedCaseInsensitiveContains(q) || ($0.network ?? "").localizedCaseInsensitiveContains(q) } }
        l.sort { a, b in
            let r: Bool
            switch sort {
            case .title: r = a.sortKey.localizedStandardCompare(b.sortKey) == .orderedAscending
            case .year: r = (a.year ?? 0) < (b.year ?? 0)
            case .added: r = (a.added ?? .distantPast) < (b.added ?? .distantPast)
            case .nextAiring: r = (a.nextAiring ?? .distantFuture) < (b.nextAiring ?? .distantFuture)
            case .previousAiring: r = (a.previousAiring ?? .distantPast) < (b.previousAiring ?? .distantPast)
            case .size: r = (a.statistics?.sizeOnDisk ?? 0) < (b.statistics?.sizeOnDisk ?? 0)
            case .episodes: r = a.percent < b.percent
            case .network: r = (a.network ?? "") < (b.network ?? "")
            }
            return ascending ? r : !r
        }
        return l
    }

    /// Selected table rows that still exist in the library.
    private var selectedIDs: [Int] {
        tableSelection.compactMap { $0 }.filter { store.series(id: $0) != nil }.sorted()
    }

    var body: some View {
        NavigationStack(path: app.path(.series)) {
            StateSwitch(state: store.state, isEmpty: store.series.isEmpty, retry: { Task { await store.load(force: true) } }) {
                let items = list
                if items.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else if layout == .grid {
                    grid(items)
                } else {
                    table(items)
                }
            }
            .navigationTitle("Series")
            .navigationSubtitle("\(list.count) of \(store.series.count)")
            .searchable(text: $search, placement: .toolbar, prompt: "Filter series")
            .toolbar { toolbar }
            .navigationDestination(for: SeriesRoute.self) { SeriesDetailView(store: store, seriesId: $0.id) }
        }
        .task { await store.load() }
        .focusedSceneValue(\.refreshAction) { Task { await store.load(force: true) } }
        .sheet(isPresented: $showAdd) { AddSeriesSheet(store: store) }
        .sheet(item: $deleting) { s in
            DeleteMediaSheet(title: s.title, exclusionLabel: "Add import list exclusion") { files, excl in
                app.run("Deleted \(s.title)") {
                    try await store.client.deleteSeries(id: s.id!, deleteFiles: files, addExclusion: excl)
                    store.removeLocal(seriesId: s.id!)
                }
            }
        }
        .sheet(item: $bulkEdit) { target in
            ArrBulkEditSheet(kind: .sonarr, count: target.count, profiles: store.profiles, rootFolders: store.rootFolders,
                             tags: store.tags, createTag: { label in
                try? await store.client.createTag(label).also { t in store.tags.append(t) }
            }) { changes in
                try await store.client.editSeries(ids: target.ids, changes)
                await store.load(force: true)
            }
        }
        .sheet(item: $bulkDelete) { target in
            DeleteMediaSheet(title: "", titles: target.ids.compactMap { store.series(id: $0)?.title },
                             exclusionLabel: "Add import list exclusion") { files, excl in
                app.run("Deleted \(target.count) series") {
                    try await store.client.deleteSeries(ids: target.ids, deleteFiles: files, addExclusion: excl)
                    target.ids.forEach { store.removeLocal(seriesId: $0) }
                    tableSelection = []
                }
            }
        }
        .sheet(item: $seasonPass) { target in SeasonPassSheet(store: store, initialSelection: Set(target.ids)) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Picker("Filter", selection: $filter) { ForEach(SeriesFilter.allCases) { Text($0.label).tag($0) } }.pickerStyle(.inline)
            } label: { Label("Filter", systemImage: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
            Menu {
                Picker("Sort By", selection: $sort) { ForEach(SeriesSort.allCases) { Text($0.label).tag($0) } }.pickerStyle(.inline)
                Divider()
                Picker("Order", selection: $ascending) { Text("Ascending").tag(true); Text("Descending").tag(false) }.pickerStyle(.inline)
                if layout == .grid {
                    Divider()
                    Picker("Poster Size", selection: $posterSize) { ForEach(PosterSize.allCases) { Text($0.label).tag($0) } }.pickerStyle(.inline)
                }
            } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
            Picker("Layout", selection: $layout) {
                ForEach(LibraryLayout.allCases) { Label($0.rawValue.capitalized, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            if layout == .list, !selectedIDs.isEmpty {
                Button { bulkEdit = BulkIDs(ids: selectedIDs) } label: {
                    Label("Edit \(selectedIDs.count) Selected", systemImage: "slider.horizontal.3")
                }
                .help("Edit \(selectedIDs.count) selected series")
            }
            Button { seasonPass = BulkIDs(ids: layout == .list ? selectedIDs : []) } label: {
                Label("Season Pass", systemImage: "square.stack.3d.up")
            }
            .help("Season Pass")
            Menu {
                Button("Search All Missing") { app.run("Searching missing episodes") { try await store.client.command("MissingEpisodeSearch", ["monitored": true]) } }
                Button("Search Cutoff Unmet") { app.run("Searching cutoff unmet") { try await store.client.command("CutoffUnmetEpisodeSearch", ["monitored": true]) } }
                Divider()
                Button("Update All Series") { app.run("Refreshing all series") { try await store.client.command("RefreshSeries") } }
                Button("RSS Sync") { app.run("RSS sync started") { try await store.client.command("RssSync") } }
            } label: { Label("Tasks", systemImage: "bolt") }
            Button { Task { await store.load(force: true) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            ManualImportToolbarButton(target: .sonarr(store))
            Button { showAdd = true } label: { Label("Add Series", systemImage: "plus") }
                .keyboardShortcut("n", modifiers: .command)
        }
    }

    private func grid(_ items: [SonarrSeries]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: posterSize.width, maximum: posterSize.width + 24), spacing: 18)], spacing: 22) {
                ForEach(items, id: \.stableID) { s in
                    NavigationLink(value: SeriesRoute(id: s.id ?? 0)) {
                        VStack(alignment: .leading, spacing: 4) {
                            PosterTile(urls: store.posterURLs(s, width: Int(posterSize.width * 2)), title: s.title,
                                       subtitle: subtitle(s), width: posterSize.width, symbol: "tv", dimmed: s.monitored == false) {
                                StatusDot(color: s.statusColor).padding(4).glassEffect(.regular, in: .circle)
                            }
                            LinearProgress(value: s.percent, tint: s.statusColor, height: 3).frame(width: posterSize.width)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { contextMenu(s) }
                }
            }
            .padding(20)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private func subtitle(_ s: SonarrSeries) -> String {
        if let next = s.nextAiring { return "Next: " + next.formatted(.relative(presentation: .named)) }
        return "\(s.episodeSummary) episodes · \(s.network ?? (s.year.map(String.init) ?? ""))"
    }

    private func table(_ items: [SonarrSeries]) -> some View {
        Table(items, selection: $tableSelection) {
            TableColumn("Title") { s in
                HStack(spacing: 8) {
                    StatusDot(color: s.statusColor)
                    RemoteImage(store.posterURLs(s, width: 92), pixelWidth: 60).frame(width: 22, height: 33).clipShape(.rect(cornerRadius: 3))
                    Text(s.title).lineLimit(1)
                }
            }
            .width(min: 220, ideal: 300)
            TableColumn("Network") { s in Text(s.network ?? "—") }.width(min: 70, ideal: 100)
            TableColumn("Profile") { s in Text(store.profileName(s.qualityProfileId)) }.width(min: 70, ideal: 100)
            TableColumn("Seasons") { s in Text("\(s.statistics?.seasonCount ?? 0)").monospacedDigit() }.width(55)
            TableColumn("Episodes") { s in
                HStack {
                    LinearProgress(value: s.percent, tint: s.statusColor).frame(width: 60)
                    Text(s.episodeSummary).monospacedDigit().font(.caption)
                }
            }
            .width(min: 110, ideal: 130)
            TableColumn("Next Airing") { s in Text(s.nextAiring.map { Fmt.dateTime($0) } ?? "—") }.width(min: 100, ideal: 140)
            TableColumn("Size") { s in Text(Fmt.bytes(s.statistics?.sizeOnDisk)).monospacedDigit() }.width(75)
            TableColumn("Status") { s in Pill(text: s.isContinuing ? "Continuing" : "Ended", color: s.isContinuing ? .green : .secondary) }.width(90)
        }
        .contextMenu(forSelectionType: SonarrSeries.ID.self) { ids in
            let ids = ids.compactMap { $0 }.sorted()
            if ids.count == 1, let s = store.series(id: ids[0]) {
                contextMenu(s)
            } else if ids.count > 1 {
                bulkMenu(ids)
            }
        } primaryAction: { ids in
            if let id = ids.first ?? nil { app.paths[.series, default: NavigationPath()].append(SeriesRoute(id: id)) }
        }
    }

    @ViewBuilder
    private func bulkMenu(_ ids: [Int]) -> some View {
        Button("Edit \(ids.count) Series…", systemImage: "slider.horizontal.3") { bulkEdit = BulkIDs(ids: ids) }
        Button("Season Pass…", systemImage: "square.stack.3d.up") { seasonPass = BulkIDs(ids: ids) }
        Divider()
        Button("Search \(ids.count) Series", systemImage: "magnifyingglass") {
            app.run("Searching \(ids.count) series") { try await store.client.searchSeries(ids: ids) }
        }
        Button("Monitor", systemImage: "bookmark") { setMonitored(ids, true) }
        Button("Unmonitor", systemImage: "bookmark.slash") { setMonitored(ids, false) }
        Button("Refresh & Scan", systemImage: "arrow.clockwise") {
            app.run("Refreshing \(ids.count) series") { for id in ids { try await store.client.refreshSeries(id: id) } }
        }
        Divider()
        Button("Delete \(ids.count) Series…", systemImage: "trash", role: .destructive) { bulkDelete = BulkIDs(ids: ids) }
    }

    private func setMonitored(_ ids: [Int], _ monitored: Bool) {
        app.run(monitored ? "Monitored \(ids.count) series" : "Unmonitored \(ids.count) series") {
            try await store.client.editSeries(ids: ids, ArrEditorChanges(monitored: monitored))
            await store.load(force: true)
        }
    }

    @ViewBuilder
    private func contextMenu(_ s: SonarrSeries) -> some View {
        if let id = s.id {
            Button("Search Monitored", systemImage: "magnifyingglass") { app.run("Searching \(s.title)") { try await store.client.searchSeries(id: id) } }
            Button(s.monitored == true ? "Unmonitor" : "Monitor", systemImage: "bookmark") {
                app.run(s.monitored == true ? "Unmonitored" : "Monitored") {
                    let target = !(s.monitored ?? false)
                    try await store.client.update(seriesId: id) { $0["monitored"] = .bool(target) }
                    await store.reload(seriesId: id)
                }
            }
            Button("Refresh & Scan", systemImage: "arrow.clockwise") { app.run("Refreshing \(s.title)") { try await store.client.refreshSeries(id: id) } }
            Button("Season Pass…", systemImage: "square.stack.3d.up") { seasonPass = BulkIDs(ids: [id]) }
            Divider()
            if let base = store.client.http.baseURL, let slug = s.titleSlug {
                Button("Open in Sonarr", systemImage: "safari") { openWeb(base.absoluteString + "/series/\(slug)") }
            }
            if let tvdb = s.tvdbId { Button("Open on TheTVDB") { openWeb("https://thetvdb.com/?tab=series&id=\(tvdb)") } }
            if let imdb = s.imdbId, !imdb.isEmpty { Button("Open on IMDb") { openWeb("https://www.imdb.com/title/\(imdb)") } }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = s }
        }
    }
}

nonisolated extension SonarrSeries {
    var sortKey: String { sortTitle ?? title.lowercased() }
}
