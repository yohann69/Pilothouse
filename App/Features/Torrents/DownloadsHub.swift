import SwiftUI
import PilothouseKit
import PilothouseUI

/// One row of the unified list: a download and the client it lives in.
nonisolated struct HubItem: Identifiable, Hashable, Sendable {
    let client: UUID
    let clientName: String
    let kind: ServiceKind
    let item: DLItem
    var id: String { "\(client)|\(item.id)" }
    // Flat sort keys (Table sorting needs Sendable key paths).
    var name: String { item.name }
    var progress: Double { item.progress }
    var downloadSpeed: Int { item.downloadSpeed }
    var uploadSpeed: Int { item.uploadSpeed }
    var size: Int64 { item.size }
}

/// Polls every configured download client (torrent and usenet) behind the family contract.
@Observable @MainActor
final class DownloadsHubStore {
    struct Client: Identifiable {
        let config: ServiceConfig
        let provider: any DownloadClientProvider
        var id: UUID { config.id }
    }
    var clients: [Client] = []
    var items: [HubItem] = []
    var history: [HubItem] = []
    var transfer: [UUID: DLTransferInfo] = [:]
    var errors: [UUID: String] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?

    func configure(_ configs: [ServiceConfig]) {
        let wanted = configs.filter { $0.enabled && DownloadClientFactory.kinds.contains($0.kind) }
        if wanted.map(\.id) == clients.map(\.id), zip(wanted, clients).allSatisfy({ $0 == $1.config }) { return }
        clients = wanted.compactMap { c in DownloadClientFactory.make(c).map { Client(config: c, provider: $0) } }
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    func stop() { loop?.cancel(); loop = nil }

    func refresh() async {
        var all: [HubItem] = [], hist: [HubItem] = []
        await withTaskGroup(of: (UUID, [HubItem], [HubItem], DLTransferInfo?, String?).self) { g in
            for c in clients {
                let provider = c.provider, cfg = c.config
                g.addTask {
                    do {
                        async let list = provider.items()
                        async let info = try? provider.transferInfo()
                        let rows = try await list.map { HubItem(client: cfg.id, clientName: cfg.name, kind: cfg.kind, item: $0) }
                        let h = provider.capabilities.contains(.history)
                            ? ((try? await provider.history(limit: 40)) ?? []).map { HubItem(client: cfg.id, clientName: cfg.name, kind: cfg.kind, item: $0) } : []
                        return (cfg.id, rows, h, await info, nil)
                    } catch {
                        return (cfg.id, [], [], nil, error.localizedDescription)
                    }
                }
            }
            for await (id, rows, h, info, err) in g {
                all += rows; hist += h
                transfer[id] = info
                errors[id] = err
            }
        }
        items = all
        history = hist
    }

    func provider(_ id: UUID) -> (any DownloadClientProvider)? { clients.first { $0.id == id }?.provider }

    /// Runs an action per client on the selected rows.
    func perform(_ rows: [HubItem], _ app: AppModel, _ label: String? = nil,
                 _ action: @escaping @Sendable (any DownloadClientProvider, [String]) async throws -> Void) {
        let groups = Dictionary(grouping: rows, by: \.client)
        app.run(label) {
            for (client, rows) in groups {
                guard let p = self.provider(client) else { continue }
                try await action(p, rows.map(\.item.id))
            }
            await self.refresh()
        }
    }
}

/// Every download, from every client, in one list.
struct DownloadsHubView: View {
    @Environment(AppModel.self) private var app
    @State private var store = DownloadsHubStore()
    @State private var selection = Set<HubItem.ID>()
    @State private var filter: Filter = .all
    @State private var client: UUID?
    @State private var search = ""
    @State private var showHistory = false
    @State private var confirmDelete: [HubItem]?
    @State private var sortOrder = [KeyPathComparator(\HubItem.name)]

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", active = "Active", downloading = "Downloading", seeding = "Seeding", paused = "Paused", processing = "Processing", errors = "Errors"
        var id: String { rawValue }
        func matches(_ s: DLState) -> Bool {
            switch self {
            case .all: true
            case .active: s.isActive
            case .downloading: s == .downloading || s == .stalled || s == .queued || s == .checking
            case .seeding: s == .seeding
            case .paused: s == .paused
            case .processing: s == .postProcessing || s == .moving
            case .errors: s == .error
            }
        }
    }

    private var rows: [HubItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return (showHistory ? store.history : store.items).filter {
            (showHistory || filter.matches($0.item.state)) && (client == nil || $0.client == client)
                && (q.isEmpty || $0.item.name.localizedCaseInsensitiveContains(q))
        }
        .sorted(using: sortOrder)
    }
    private var selected: [HubItem] { (showHistory ? store.history : store.items).filter { selection.contains($0.id) } }
    private var caps: DLCapabilities {
        let sets = Set(selected.map(\.client)).compactMap { id in store.provider(id)?.capabilities }
        return sets.dropFirst().reduce(sets.first ?? []) { $0.intersection($1) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.clients.isEmpty {
                ContentUnavailableView("No Download Clients", systemImage: "arrow.down.circle",
                                       description: Text("Add qBittorrent, Transmission, Deluge, rTorrent, SABnzbd or NZBGet in Settings → Connections."))
            } else {
                table
            }
        }
        .navigationTitle("All Downloads")
        .navigationSubtitle("\(store.items.count) items · \(store.clients.count) client\(store.clients.count == 1 ? "" : "s")")
        .searchable(text: $search, placement: .toolbar, prompt: "Filter downloads")
        .toolbar { toolbar }
        .task {
            store.configure(DownloadClientFactory.kinds.flatMap { app.instances($0) })
            store.start()
        }
        .onDisappear { store.stop() }
        .confirmationDialog("Delete \(confirmDelete?.count ?? 0) download(s)?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete") { delete(confirmDelete ?? [], data: false) }
            Button("Delete with Files", role: .destructive) { delete(confirmDelete ?? [], data: true) }
        }
    }

    private var header: some View {
        HStack(spacing: Space.xs) {
            Picker("", selection: $showHistory) { Text("Queue").tag(false); Text("History").tag(true) }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .disabled(!store.clients.contains { $0.provider.capabilities.contains(.history) })
            if !showHistory {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.xxs) {
                        ForEach(Filter.allCases) { f in
                            let n = store.items.filter { f.matches($0.item.state) }.count
                            GlassChip("\(f.rawValue) \(n)", selected: filter == f) { filter = f }
                        }
                    }
                }
            }
            Spacer()
            if store.clients.count > 1 {
                Picker("Client", selection: $client) {
                    Text("All Clients").tag(UUID?.none)
                    ForEach(store.clients) { c in Text(c.config.name).tag(UUID?.some(c.id)) }
                }
                .fixedSize()
            }
        }
        .padding(Space.m)
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { r in
                HStack(spacing: 8) {
                    Image(systemName: r.item.protocol == .usenet ? "newspaper" : "arrow.down.circle")
                        .foregroundStyle(color(r.item.state))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.item.name).lineLimit(1)
                        if let stage = r.item.postProcessingStage ?? r.item.errorMessage {
                            Text(stage).font(.caption).foregroundStyle(r.item.state == .error ? .red : .secondary).lineLimit(1)
                        }
                    }
                }
                .help(r.item.name)
            }
            .width(min: 220, ideal: 360)
            TableColumn("Client") { (r: HubItem) in Label(r.clientName, systemImage: r.kind.symbol).labelStyle(.titleAndIcon).foregroundStyle(.secondary) }
                .width(min: 90, ideal: 120)
            TableColumn("Progress", value: \.progress) { r in
                HStack(spacing: 6) {
                    LinearProgress(value: r.item.progress, tint: color(r.item.state), height: 5)
                    Text(Fmt.percent(r.item.progress)).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                }
            }
            .width(min: 110, ideal: 150)
            TableColumn("State") { (r: HubItem) in Text(label(r.item.state)).foregroundStyle(color(r.item.state)) }.width(90)
            TableColumn("Down", value: \.downloadSpeed) { r in Text(r.item.downloadSpeed > 0 ? Fmt.speed(r.item.downloadSpeed) : "—").monospacedDigit() }.width(80)
            TableColumn("Up", value: \.uploadSpeed) { r in Text(r.item.uploadSpeed > 0 ? Fmt.speed(r.item.uploadSpeed) : "—").monospacedDigit() }.width(80)
            TableColumn("ETA") { (r: HubItem) in Text(r.item.eta.map { Fmt.eta(Int($0)) } ?? "—").monospacedDigit() }.width(70)
            TableColumn("Size", value: \.size) { r in Text(r.item.size.byteString).monospacedDigit() }.width(80)
            TableColumn("Category") { (r: HubItem) in Text(r.item.category ?? r.item.tags.joined(separator: ", ")).foregroundStyle(.secondary) }.width(min: 70, ideal: 100)
        }
        .contextMenu(forSelectionType: HubItem.ID.self) { ids in menu(for: (showHistory ? store.history : store.items).filter { ids.contains($0.id) }) }
    }

    @ViewBuilder
    private func menu(for rows: [HubItem]) -> some View {
        let c = Set(rows.map(\.client)).compactMap { store.provider($0)?.capabilities }.reduce(DLCapabilities(rawValue: ~0)) { $0.intersection($1) }
        if showHistory {
            if c.contains(.retry) { Button("Retry") { store.perform(rows, app, "Retrying") { try await $0.retry($1) } } }
            Button("Remove from History", role: .destructive) { store.perform(rows, app, "Removed") { try await $0.deleteHistory($1, deleteData: false) } }
        } else {
            Button("Resume") { store.perform(rows, app) { try await $0.resume($1) } }
            Button("Pause") { store.perform(rows, app) { try await $0.pause($1) } }
            if c.contains(.priority) {
                Menu("Priority") {
                    ForEach([(2, "Force"), (1, "High"), (0, "Normal"), (-1, "Low")], id: \.0) { p, name in
                        Button(name) { store.perform(rows, app, "Priority set") { try await $0.setPriority($1, priority: p) } }
                    }
                }
            }
            if c.contains(.queueOrder) {
                Button("Move to Top") { store.perform(rows, app) { try await $0.moveInQueue($1, toTop: true) } }
                Button("Move to Bottom") { store.perform(rows, app) { try await $0.moveInQueue($1, toTop: false) } }
            }
            if c.contains(.recheck) { Button("Recheck") { store.perform(rows, app, "Rechecking") { try await $0.recheck($1) } } }
            if c.contains(.reannounce) { Button("Reannounce") { store.perform(rows, app, "Reannounced") { try await $0.reannounce($1) } } }
            Button("Copy Name") { copyToPasteboard(rows.map(\.item.name).joined(separator: "\n")) }
            Divider()
            Button("Delete…", role: .destructive) { confirmDelete = rows }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { store.perform(selected, app) { try await $0.resume($1) } } label: { Label("Resume", systemImage: "play.fill") }
                .disabled(selected.isEmpty || showHistory)
            Button { store.perform(selected, app) { try await $0.pause($1) } } label: { Label("Pause", systemImage: "pause.fill") }
                .disabled(selected.isEmpty || showHistory)
            Button { confirmDelete = selected } label: { Label("Delete", systemImage: "trash") }
                .disabled(selected.isEmpty || showHistory)
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            let down = store.transfer.values.reduce(0) { $0 + $1.downloadSpeed }, up = store.transfer.values.reduce(0) { $0 + $1.uploadSpeed }
            HStack(spacing: 10) {
                Label(Fmt.speed(down), systemImage: "arrow.down").foregroundStyle(.blue)
                Label(Fmt.speed(up), systemImage: "arrow.up").foregroundStyle(.green)
            }
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 8)
        }
    }

    private func delete(_ rows: [HubItem], data: Bool) {
        selection.subtract(rows.map(\.id))
        store.perform(rows, app, data ? "Deleted with files" : "Deleted") { try await $0.delete($1, deleteData: data) }
    }

    private func label(_ s: DLState) -> String {
        switch s {
        case .queued: "Queued"; case .checking: "Checking"; case .downloading: "Downloading"; case .stalled: "Stalled"
        case .paused: "Paused"; case .seeding: "Seeding"; case .completed: "Completed"; case .postProcessing: "Processing"
        case .moving: "Moving"; case .error: "Error"; case .unknown: "—"
        }
    }

    private func color(_ s: DLState) -> Color {
        switch s {
        case .downloading: .blue; case .seeding: .green; case .completed: .teal; case .paused: .gray
        case .stalled: .orange; case .error: .red; case .postProcessing, .moving, .checking: .purple; default: .secondary
        }
    }
}
