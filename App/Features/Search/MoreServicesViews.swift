import SwiftUI
import PilothouseKit
import PilothouseUI

// MARK: - Jackett

struct JackettView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var results: [JackettResult] = []
    @State private var failed: [String] = []
    @State private var indexers: [JackettIndexer] = []
    @State private var searching = false
    @State private var sortOrder = [KeyPathComparator(\JackettResult.seeders, order: .reverse)]
    private var client: JackettClient? { app.instances(.jackett).first.map(JackettClient.init) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("", text: $query, prompt: Text("Search every Jackett indexer")).textFieldStyle(.roundedBorder).onSubmit(search)
                Button("Search", action: search).buttonStyle(.glassProminent).disabled(query.isEmpty || searching)
                if searching { ProgressView().controlSize(.small) }
            }
            .padding(Space.m)
            if !failed.isEmpty {
                Label("No answer from: " + failed.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, Space.m).padding(.bottom, Space.xs)
            }
            Table(results.sorted(using: sortOrder), sortOrder: $sortOrder) {
                TableColumn("Title", value: \.title) { r in Text(r.title).lineLimit(1).help(r.title) }
                TableColumn("Indexer", value: \.tracker) { r in Text(r.tracker).foregroundStyle(.secondary) }.width(120)
                TableColumn("Size", value: \.size) { r in Text(r.size.byteString).monospacedDigit() }.width(80)
                TableColumn("Seeders", value: \.seeders) { r in Text("\(r.seeders)").monospacedDigit().foregroundStyle(.green) }.width(60)
                TableColumn("") { (r: JackettResult) in
                    if let u = r.downloadURL, app.torrents != nil {
                        Button("Download") { app.run("Sent to qBittorrent") { try await app.torrents?.client.add(urls: [u], options: QBAddOptions()) } }
                            .controlSize(.small)
                    }
                }
                .width(90)
            }
            .overlay {
                if results.isEmpty && !searching {
                    ContentUnavailableView("\(indexers.count) indexer\(indexers.count == 1 ? "" : "s") ready", systemImage: "magnifyingglass",
                                           description: Text(indexers.filter { $0.lastError != nil }.isEmpty ? "Search across all of them at once." :
                                                                "\(indexers.filter { $0.lastError != nil }.count) reported an error recently."))
                }
            }
        }
        .navigationTitle("Jackett")
        .task { indexers = (try? await client?.indexers()) ?? [] }
    }

    private func search() {
        guard let client, !query.isEmpty else { return }
        searching = true
        Task {
            do { let r = try await client.search(query); results = r.results; failed = r.failed }
            catch { app.flash(error.localizedDescription, .error) }
            searching = false
        }
    }
}

// MARK: - Ombi

struct OmbiRequestsView: View {
    @Environment(AppModel.self) private var app
    @State private var requests: [OmbiRequest] = []
    @State private var state: LoadState = .idle
    @State private var filter = "Pending"
    private var client: OmbiClient? { app.instances(.ombi).first.map(OmbiClient.init) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $filter) { ForEach(["Pending", "Approved", "Available", "Denied", "All"], id: \.self) { Text($0).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(Space.m)
            StateSwitch(state: state, isEmpty: state != .loaded, retry: { Task { await load() } }) {
                List(requests.filter { filter == "All" || $0.status == filter }) { r in
                    HStack(spacing: Space.s) {
                        RemoteImage([TMDB.image(r.posterPath, "w185")], pixelWidth: 185) { GeneratedArtwork(title: r.title) }
                            .frame(width: 36, height: 54).clipShape(.rect(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title + (r.year.map { " (\($0))" } ?? "")).font(.body.weight(.medium))
                            Text("\(r.isMovie ? "Movie" : "Show") · \(r.requestedBy ?? "someone") · \(r.requestedDate.map { Fmt.relative($0) } ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Pill(text: r.status, color: r.status == "Pending" ? .orange : r.status == "Denied" ? .red : .green)
                        if r.status == "Pending" {
                            Button("Approve") { act(r, approve: true) }.buttonStyle(.glassProminent).controlSize(.small)
                            Button("Deny") { act(r, approve: false) }.controlSize(.small)
                        }
                    }
                }
                .overlay { if requests.isEmpty { ContentUnavailableView("No Requests", systemImage: "tray") } }
            }
        }
        .navigationTitle("Ombi Requests")
        .task { await load() }
    }

    private func act(_ r: OmbiRequest, approve: Bool) {
        app.run(approve ? "Approved \(r.title)" : "Denied \(r.title)") {
            if approve { try await client?.approve(r) } else { try await client?.deny(r) }
            await load()
        }
    }

    private func load() async {
        guard let client else { return }
        if state != .loaded { state = .loading }
        do { requests = try await client.requests(); state = .loaded } catch { state = .failed(error.localizedDescription) }
    }
}

// MARK: - Viewing (Tautulli)

struct ViewingInsightsView: View {
    @Environment(AppModel.self) private var app
    @State private var sessions: [TautulliSession] = []
    @State private var stats: [String: [TautulliStat]] = [:]
    @State private var history: [TautulliHistoryItem] = []
    @State private var days = 30
    @State private var error: String?
    private var client: TautulliClient? { app.instances(.tautulli).first.map(TautulliClient.init) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                section("Now Playing") {
                    if sessions.isEmpty { Text("Nobody is watching right now.").foregroundStyle(.secondary) }
                    ForEach(sessions) { s in
                        HStack(spacing: Space.s) {
                            Image(systemName: s.state == "paused" ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                                .foregroundStyle(s.state == "paused" ? .orange : .green)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.title).font(.body.weight(.semibold))
                                Text([s.subtitle, s.user, s.player].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                ProgressView(value: s.progress).tint(.accentColor)
                            }
                            Pill(text: s.decision == "transcode" ? "Transcoding" : s.decision == "copy" ? "Direct stream" : "Direct play",
                                 color: s.decision == "transcode" ? .orange : .green)
                        }
                    }
                }
                HStack(alignment: .top, spacing: Space.l) {
                    statColumn("Most watched movies", "top_movies")
                    statColumn("Most watched shows", "top_tv")
                    statColumn("Most active people", "top_users")
                }
                section("Recently Watched") {
                    ForEach(history.prefix(25)) { h in
                        HStack {
                            Text(h.title).lineLimit(1)
                            Spacer()
                            Text("\(h.user) · \(h.percent)%").font(.caption).foregroundStyle(.secondary)
                            if let d = h.date { Text(Fmt.relative(d)).font(.caption).foregroundStyle(.tertiary).frame(width: 90, alignment: .trailing) }
                        }
                    }
                }
            }
            .padding(Space.l)
        }
        .navigationTitle("Viewing")
        .toolbar {
            Picker("Period", selection: $days) { Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365) }
                .pickerStyle(.segmented)
        }
        .task(id: days) { await load() }
        .task { while !Task.isCancelled { sessions = (try? await client?.activity()) ?? sessions; try? await Task.sleep(for: .seconds(10)) } }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s) { Text(LocalizedStringKey(title)).font(.headline); c() }
            .padding(Space.l).frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
    }

    private func statColumn(_ title: String, _ key: String) -> some View {
        section(title) {
            let rows = stats[key] ?? []
            if rows.isEmpty { Text("No plays yet").foregroundStyle(.secondary) }
            ForEach(Array(rows.prefix(8).enumerated()), id: \.element.id) { i, r in
                HStack {
                    Text("\(i + 1)").font(.callout.monospacedDigit().weight(.bold)).foregroundStyle(.tertiary).frame(width: 20)
                    Text(r.title).lineLimit(1)
                    Spacer()
                    Text("\(r.count) plays").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func load() async {
        guard let client else { return }
        do {
            async let s = client.homeStats(days: days)
            async let h = client.history(length: 50)
            stats = try await s
            history = (try? await h) ?? []
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
