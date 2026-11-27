import SwiftUI
import PilothouseKit
import PilothouseUI

/// Maintainerr state shared by Manage (Maintenance screen) and Library (Leaving Soon, title notices).
@Observable @MainActor
final class MaintainerrHub {
    static let shared = MaintainerrHub()

    struct Leaving: Identifiable, Hashable {
        let media: MaintainerrMedia
        let collection: MaintainerrCollection
        var id: Int { media.id }
    }

    var client: MaintainerrClient?
    var collections: [MaintainerrCollection] = []
    var media: [Int: [MaintainerrMedia]] = [:]           // by collection
    var groups: [MaintainerrRuleGroup] = []
    var exclusions: [Int: [MaintainerrExclusion]] = [:]  // by rule group
    var state: LoadState = .idle
    private var configID: UUID?
    private var loadedAt: Date?

    func configure(_ config: ServiceConfig?) {
        guard config?.id != configID else { return }
        configID = config?.id
        client = config.map(MaintainerrClient.init)
        collections = []; media = [:]; groups = []; exclusions = [:]; loadedAt = nil
    }

    func load(force: Bool = false) async {
        guard let client else { return }
        if !force, let t = loadedAt, Date().timeIntervalSince(t) < 120 { return }
        if collections.isEmpty { state = .loading }
        do {
            async let c = client.collections()
            async let g = client.ruleGroups()
            let (cols, grps) = try await (c, g)
            var m: [Int: [MaintainerrMedia]] = [:]
            for col in cols { m[col.id] = (try? await client.media(in: col)) ?? [] }
            var ex: [Int: [MaintainerrExclusion]] = [:]
            for grp in grps { ex[grp.id] = (try? await client.exclusions(ruleGroupID: grp.id)) ?? [] }
            collections = cols; groups = grps; media = m; exclusions = ex
            loadedAt = .now
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Everything scheduled for deletion, soonest first.
    var leaving: [Leaving] {
        collections.filter(\.isActive).flatMap { c in (media[c.id] ?? []).map { Leaving(media: $0, collection: c) } }
            .filter { $0.media.deleteDate != nil }
            .sorted { ($0.media.deleteDate ?? .distantFuture) < ($1.media.deleteDate ?? .distantFuture) }
    }

    /// The soonest deletion for a library title (matched by TMDB, TVDB or IMDb id).
    func leaving(for item: CinemaItem) -> Leaving? {
        leaving.first { l in
            (item.tmdbID != nil && l.media.tmdbID == item.tmdbID) || (item.tvdbID != nil && l.media.tvdbID == item.tvdbID)
                || (item.imdbID != nil && l.media.imdbID == item.imdbID)
        }
    }

    func groupFor(_ collection: MaintainerrCollection) -> MaintainerrRuleGroup? { groups.first { $0.collectionID == collection.id } }

    /// "Keep it": exclude from the rule group that put it in the collection.
    func keep(_ l: Leaving, app: AppModel) {
        guard let client else { return }
        let group = groupFor(l.collection)?.id
        app.run("\(l.media.title) will be kept") {
            try await client.exclude(mediaServerID: l.media.mediaServerID, ruleGroupID: group)
            await self.load(force: true)
        }
    }

    func removeExclusion(_ e: MaintainerrExclusion, app: AppModel) {
        guard let client else { return }
        app.run("\(e.title ?? "Title") can be cleaned up again") {
            try await client.removeExclusion(id: e.id)
            await self.load(force: true)
        }
    }
}

extension MaintainerrMedia {
    var countdown: String {
        guard let d = daysLeft else { return "" }
        switch d { case 0: return "Leaving today"; case 1: return "Leaving tomorrow"; default: return "Leaving in \(d) days" }
    }
}

// MARK: - Manage: Maintenance screen

struct MaintenanceView: View {
    @Environment(AppModel.self) private var app
    @State private var hub = MaintainerrHub.shared
    @State private var tab = 0
    @State private var confirmRun = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) { Text("Leaving Soon").tag(0); Text("Rules").tag(1); Text("Exclusions").tag(2) }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(Space.m)
            StateSwitch(state: hub.state, isEmpty: hub.collections.isEmpty, retry: { Task { await hub.load(force: true) } }) {
                switch tab {
                case 0: leavingView
                case 1: rulesView
                default: exclusionsView
                }
            }
        }
        .navigationTitle("Maintenance")
        .navigationSubtitle("\(hub.leaving.count) titles scheduled · " + Int64(hub.leaving.reduce(0) { $0 + $1.media.size }).byteString)
        .toolbar {
            ToolbarItemGroup {
                Button { confirmRun = true } label: { Label("Run Rules", systemImage: "play.circle") }
                    .help("Evaluate every rule now")
                Button { Task { await hub.load(force: true) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .task {
            hub.configure(app.instances(.maintainerr).first)
            await hub.load()
        }
        .confirmationDialog("Run all Maintainerr rules now?", isPresented: $confirmRun) {
            Button("Run Rules") { app.run("Rules are running") { try await hub.client?.runRules() } }
        } message: { Text("Titles that match will be added to their collections; deletions still wait for each collection's delay.") }
    }

    private var leavingView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                ForEach(hub.collections) { col in
                    let items = (hub.media[col.id] ?? []).sorted { ($0.deleteDate ?? .distantFuture) < ($1.deleteDate ?? .distantFuture) }
                    VStack(alignment: .leading, spacing: Space.s) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(col.title).font(.title3.bold())
                            if !col.isActive { Pill(text: "Paused", color: .gray) }
                            Spacer()
                            Text("\(items.count) \(items.first?.isEpisodeLevel == true ? "episodes" : "titles") · \(col.totalSize.byteString)" + (col.deleteAfterDays.map { " · deleted after \($0) days" } ?? ""))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: Space.m, alignment: .top)], spacing: Space.l) {
                            // Episodes of the same show become one tile (a show can have dozens leaving).
                            ForEach(Self.grouped(items), id: \.first!.id) { group in
                                if group.count > 1 || group[0].isEpisodeLevel {
                                    LeavingShowTile(episodes: group, collection: col)
                                } else {
                                    LeavingTile(media: group[0], collection: col)
                                }
                            }
                        }
                    }
                    .padding(Space.l)
                    .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
                }
            }
            .padding(Space.l)
        }
    }

    /// Groups episodes by show (keeping the soonest first), movies stay alone.
    static func grouped(_ items: [MaintainerrMedia]) -> [[MaintainerrMedia]] {
        var order: [String] = []
        var groups: [String: [MaintainerrMedia]] = [:]
        for m in items {
            let key = m.showTitle.map { "show:" + $0 } ?? "id:\(m.id)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(m)
        }
        return order.map { groups[$0]! }
    }

    private var rulesView: some View {
        List(hub.groups) { g in
            HStack {
                Image(systemName: g.isActive ? "checkmark.circle.fill" : "pause.circle").foregroundStyle(g.isActive ? .green : .gray)
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.name).font(.body.weight(.medium))
                    Text("\(g.ruleCount) condition\(g.ruleCount == 1 ? "" : "s") · \(g.dataType)" + (g.schedule.map { " · \($0)" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                let count = hub.collections.first { $0.id == g.collectionID }.map { (hub.media[$0.id] ?? []).count } ?? 0
                Text("\(count) matched").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let base = hub.client?.http.baseURL {
                    Button("Edit in Maintainerr") { openWeb(base.absoluteString + "/rules") }.buttonStyle(.link)
                }
            }
            .padding(.vertical, 3)
        }
    }

    private var exclusionsView: some View {
        let all = hub.groups.flatMap { g in (hub.exclusions[g.id] ?? []).map { (g, $0) } }
        return List(all, id: \.1.id) { g, e in
            HStack {
                Image(systemName: "shield.lefthalf.filled").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title ?? "Item \(e.mediaServerID)").font(.body.weight(.medium))
                    Text("Protected from “\(g.name)”").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Remove Exclusion") { hub.removeExclusion(e, app: app) }.controlSize(.small)
            }
        }
        .overlay { if all.isEmpty { ContentUnavailableView("No Exclusions", systemImage: "shield", description: Text("Titles you choose to keep appear here.")) } }
    }
}

/// A show with episodes leaving: one poster, how many episodes and which seasons, the soonest countdown.
private struct LeavingShowTile: View {
    let episodes: [MaintainerrMedia]
    let collection: MaintainerrCollection
    @Environment(AppModel.self) private var app
    @State private var showList = false

    var body: some View {
        let first = episodes[0]
        let seasons = Array(Set(episodes.compactMap(\.season))).sorted()
        let size = episodes.reduce(Int64(0)) { $0 + $1.size }
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage([first.posterURL], pixelWidth: 300) { GeneratedArtwork(title: first.showTitle ?? first.title, symbol: "tv") }
                .aspectRatio(2/3, contentMode: .fill)
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    Text("\(episodes.count)").font(.caption.weight(.heavy).monospacedDigit()).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .glassEffect(.regular.tint(.black.opacity(0.4)), in: .capsule).padding(6)
                        .help("\(episodes.count) episode\(episodes.count == 1 ? "" : "s") leaving")
                }
                .overlay(alignment: .bottom) {
                    Text(first.countdown).font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background((first.daysLeft ?? 99) <= 3 ? Color.red : Color.orange, in: .capsule)
                        .padding(6)
                }
            Text(first.showTitle ?? first.title).font(.caption.weight(.medium)).lineLimit(1)
            Text("\(episodes.count) ep. · \(seasons.map { "S\($0)" }.joined(separator: ", ")) · \(size.byteString)")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(.rect)
        .onTapGesture { showList = true }
        .popover(isPresented: $showList, arrowEdge: .trailing) {
            List(episodes) { e in
                HStack {
                    Text(e.season.map { s in "S\(s)" + (e.episode.map { "·E\($0)" } ?? "") } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                    Text(e.title).lineLimit(1)
                    Spacer()
                    Text(e.countdown).font(.caption).foregroundStyle((e.daysLeft ?? 99) <= 3 ? .red : .orange)
                }
                .contextMenu { Button("Keep (Exclude from Rule)") { MaintainerrHub.shared.keep(.init(media: e, collection: collection), app: app) } }
            }
            .frame(width: 380, height: min(420, CGFloat(episodes.count) * 30 + 30))
        }
        .contextMenu {
            Button("Keep All \(episodes.count) Episodes (Exclude from Rule)") {
                for e in episodes { MaintainerrHub.shared.keep(.init(media: e, collection: collection), app: app) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(first.showTitle ?? first.title), \(episodes.count) episodes leaving, \(first.countdown)")
        .accessibilityAddTraits(.isButton)
    }
}

private struct LeavingTile: View {
    let media: MaintainerrMedia
    let collection: MaintainerrCollection
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage([media.posterURL], pixelWidth: 300) { GeneratedArtwork(title: media.title) }
                .aspectRatio(2/3, contentMode: .fill)
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .bottom) {
                    Text(media.countdown).font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background((media.daysLeft ?? 99) <= 3 ? Color.red : Color.orange, in: .capsule)
                        .padding(6)
                }
            Text(media.title).font(.caption.weight(.medium)).lineLimit(1)
            Text(media.size.byteString).font(.caption2).foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Keep (Exclude from Rule)") { MaintainerrHub.shared.keep(.init(media: media, collection: collection), app: app) }
        }
    }
}

// MARK: - Library: Leaving Soon shelf + title notice

struct LeavingSoonShelf: View {
    @Environment(AppModel.self) private var app
    @State private var hub = MaintainerrHub.shared

    var body: some View {
        let library = CinemaCatalog.movies(app) + CinemaCatalog.shows(app)
        // One entry per library title (TV collections list several seasons/episodes of the same show).
        var seen = Set<String>()
        let rows: [(CinemaItem, MaintainerrHub.Leaving)] = hub.leaving.compactMap { l in
            guard (l.media.daysLeft ?? 99) <= 21,
                  let item = library.first(where: { ($0.tmdbID != nil && $0.tmdbID == l.media.tmdbID) || ($0.tvdbID != nil && $0.tvdbID == l.media.tvdbID) }),
                  seen.insert(item.id).inserted else { return nil }
            return (item, l)
        }
        if !rows.isEmpty {
            Shelf(title: "Leaving Soon", subtitle: "Watch them before your library makes room") {
                ForEach(rows, id: \.0.id) { item, l in
                    VStack(alignment: .leading, spacing: 8) {
                        CinemaPoster(item: item, width: 150)
                        Text(l.media.countdown).font(.system(size: 12, weight: .bold))
                            .foregroundStyle((l.media.daysLeft ?? 99) <= 3 ? Color(red: 1, green: 0.4, blue: 0.35) : Cinema.ember)
                    }
                }
            }
        }
    }
}

/// On a title page: "Leaving in 3 days" with a one-click Keep.
struct LeavingNotice: View {
    let item: CinemaItem
    @Environment(AppModel.self) private var app
    @State private var hub = MaintainerrHub.shared

    var body: some View {
        if let l = hub.leaving(for: item) {
            HStack(spacing: 12) {
                Image(systemName: "hourglass").foregroundStyle(Cinema.ember)
                VStack(alignment: .leading, spacing: 1) {
                    Text(l.media.countdown).font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper)
                    Text("Your library's “\(l.collection.title)” rule will remove it.").font(.system(size: 12)).foregroundStyle(Cinema.mist)
                }
                Button("Keep It") { Sound.play(.pop); hub.keep(l, app: app) }
                    .buttonStyle(CinemaSecondaryButton())
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.black.opacity(0.45), in: .capsule)
            .overlay(Capsule().strokeBorder(Cinema.ember.opacity(0.4)))
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
    }
}
