import SwiftUI
import PilothouseKit
import PilothouseUI

/// A title (movie, or a season of a series) whose files are below the profile cutoff.
struct UpgradeCandidate: Identifiable {
    enum Media {
        case movie(RadarrStore, movieId: Int)
        case season(SonarrStore, seriesId: Int, season: Int, episodeIds: [Int])
    }

    let id: String
    let media: Media
    let instance: String
    let title: String
    let subtitle: String
    let posterURLs: [URL?]
    let current: ArrQualityInfo?
    let target: ArrQualityInfo?
    let targetName: String
    let profileName: String
    let gap: Int
    let size: Int64
    let hints: [String]

    var kind: ServiceKind { if case .movie = media { .radarr } else { .sonarr } }
    var resolutionJump: Int { (target?.resolution ?? 0) - (current?.resolution ?? 0) }
    var searchTitle: String { title + (subtitle.isEmpty ? "" : " · \(subtitle)") }
}

enum UpgradeScope: String, CaseIterable, Identifiable {
    case all, movies, series
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .series: "Series"
        }
    }
}

enum UpgradeSort: String, CaseIterable, Identifiable {
    case gap, size, title
    var id: String { rawValue }
    var label: String {
        switch self {
        case .gap: "Biggest Quality Gap"
        case .size: "Size on Disk"
        case .title: "Title"
        }
    }
}

/// NEW-1 Upgrade Radar: everything below its quality cutoff, biggest gains first.
struct UpgradesView: View {
    @Environment(AppModel.self) private var app
    @State private var candidates: [UpgradeCandidate] = []
    @State private var state: LoadState = .idle
    @State private var scope = UpgradeScope.all
    @State private var sort = UpgradeSort.gap
    @State private var search = ""
    @State private var interactive: UpgradeCandidate?
    @State private var confirmSearchAll = false

    private var visible: [UpgradeCandidate] {
        let q = search.trimmingCharacters(in: .whitespaces)
        var list = candidates.filter { c in
            switch scope {
            case .all: true
            case .movies: c.kind == .radarr
            case .series: c.kind == .sonarr
            }
        }
        if !q.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.targetName.localizedCaseInsensitiveContains(q) } }
        list.sort { a, b in
            switch sort {
            case .gap: (a.gap, a.resolutionJump, a.size) > (b.gap, b.resolutionJump, b.size)
            case .size: a.size > b.size
            case .title: a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
        return list
    }

    private var multiInstance: Bool { app.allRadarr.count + app.allSonarr.count > 2 || app.allRadarr.count > 1 || app.allSonarr.count > 1 }

    var body: some View {
        StateSwitch(state: state, isEmpty: candidates.isEmpty && state != .loaded, retry: { Task { await load() } }) {
            let list = visible
            if candidates.isEmpty {
                ContentUnavailableView("Everything Meets Its Cutoff", systemImage: "checkmark.seal",
                                       description: Text("No monitored title has files below its quality profile's cutoff."))
            } else if list.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ScrollView {
                    LazyVStack(spacing: Space.s) {
                        summary(list).padding(.bottom, Space.xs)
                        ForEach(list) { c in
                            UpgradeRow(candidate: c, showsInstance: multiInstance,
                                       search: { searchNow([c]) }, interactive: { interactive = c })
                        }
                    }
                    .padding(Space.l)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .navigationTitle("Upgrades")
        .navigationSubtitle(candidates.isEmpty ? "" : "\(visible.count) below cutoff")
        .searchable(text: $search, placement: .toolbar, prompt: "Filter upgrades")
        .toolbar { toolbar }
        .task { await load() }
        .focusedSceneValue(\.refreshAction) { Task { await load() } }
        .sheet(item: $interactive) { c in releasesSheet(c) }
        .confirmationDialog("Search for \(visible.count) upgrades?", isPresented: $confirmSearchAll) {
            Button("Search \(visible.count) Titles") { searchNow(visible) }
        } message: {
            Text("Every visible title is sent to its indexers. Large batches can hit indexer API limits.")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if app.isConfigured(.radarr) && app.isConfigured(.sonarr) {
                Picker("Show", selection: $scope) {
                    ForEach(UpgradeScope.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(UpgradeSort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            Button {
                if visible.count > 10 { confirmSearchAll = true } else { searchNow(visible) }
            } label: { Label("Search All Visible", systemImage: "sparkle.magnifyingglass") }
            .disabled(visible.isEmpty)
            .help("Run an automatic search for every visible title")
        }
    }

    // MARK: Summary

    private func summary(_ list: [UpgradeCandidate]) -> some View {
        let total = list.reduce(Int64(0)) { $0 + $1.size }
        let to4K = list.filter { ($0.target?.resolution ?? 0) >= 2160 && ($0.current?.resolution ?? 0) < 2160 }.count
        let biggest = list.map(\.gap).max() ?? 0
        return HStack(spacing: Space.s) {
            StatTile(title: "Below cutoff", value: "\(list.count)", symbol: "arrow.up.right.circle.fill", tint: .orange)
            StatTile(title: "Currently on disk", value: total.byteString, symbol: "internaldrive", tint: .blue)
            StatTile(title: "Could go 4K", value: "\(to4K)", symbol: "4k.tv", tint: .purple)
            StatTile(title: "Biggest jump", value: biggest == 1 ? "1 tier" : "\(biggest) tiers", symbol: "chart.line.uptrend.xyaxis", tint: .green)
        }
    }

    // MARK: Actions

    private func searchNow(_ list: [UpgradeCandidate]) {
        var movies: [ObjectIdentifier: (RadarrStore, [Int])] = [:]
        var episodes: [ObjectIdentifier: (SonarrStore, [Int])] = [:]
        for c in list {
            switch c.media {
            case .movie(let s, let id): movies[ObjectIdentifier(s), default: (s, [])].1.append(id)
            case .season(let s, _, _, let ids): episodes[ObjectIdentifier(s), default: (s, [])].1 += ids
            }
        }
        let message = list.count == 1 ? "Searching for \(list[0].title)" : "Searching for \(list.count) upgrades"
        app.run(message) {
            for (s, ids) in movies.values { try await s.client.searchMovies(ids: ids) }
            for (s, ids) in episodes.values { try await s.client.searchEpisodes(ids: ids) }
        }
    }

    @ViewBuilder
    private func releasesSheet(_ c: UpgradeCandidate) -> some View {
        switch c.media {
        case .movie(let s, let id):
            ReleasesSheet(title: c.searchTitle,
                          load: { try await s.client.releases(movieId: id) },
                          grab: { try await s.client.grab(release: $0, movieId: id) })
        case .season(let s, let seriesId, let season, let ids):
            ReleasesSheet(title: c.searchTitle, load: {
                if ids.count == 1 { return try await s.client.releases(episodeId: ids[0]) }
                return try await s.client.releases(seriesId: seriesId, seasonNumber: season)
            }, grab: { try await s.client.grab(release: $0) })
        }
    }

    // MARK: Loading

    private func load() async {
        if candidates.isEmpty { state = .loading }
        var out: [UpgradeCandidate] = []
        var err: String?
        for r in app.allRadarr {
            do {
                await r.load()
                let movies = try await fetchAll { try await r.client.wantedCutoff(page: $0, pageSize: 250) }
                out += movies.compactMap { candidate(r, $0) }
            } catch { err = error.localizedDescription }
        }
        for s in app.allSonarr {
            do {
                await s.load()
                let eps = try await fetchAll { try await s.client.wantedCutoff(page: $0, pageSize: 250, includeEpisodeFile: true) }
                let groups = Dictionary(grouping: eps) { "\($0.seriesId)-\($0.seasonNumber)" }
                out += groups.values.compactMap { candidate(s, $0) }
            } catch { err = error.localizedDescription }
        }
        candidates = out
        state = (err != nil && out.isEmpty) ? .failed(err!) : .loaded
    }

    private func fetchAll<T>(_ fetch: (Int) async throws -> ArrPage<T>) async throws -> [T] {
        var out: [T] = []
        for page in 1...40 {
            let p = try await fetch(page)
            out += p.records
            if p.records.isEmpty || out.count >= p.totalRecords { break }
        }
        return out
    }

    private func candidate(_ r: RadarrStore, _ m: RadarrMovie) -> UpgradeCandidate? {
        guard let id = m.id else { return nil }
        let profile = r.profiles.first { $0.id == m.qualityProfileId }
        let current = m.statistics?.movieFileQualities?.first ?? m.movieFile?.quality?.quality ?? r.movie(id: id)?.movieFile?.quality?.quality
        return make(id: "r\(r.config.id)-\(id)", media: .movie(r, movieId: id), instance: r.name, title: m.title,
                    subtitle: m.year.map(String.init) ?? "", posters: r.posterURLs(m, width: 200),
                    profile: profile, current: current, size: m.fileSize)
    }

    private func candidate(_ s: SonarrStore, _ eps: [SonarrEpisode]) -> UpgradeCandidate? {
        guard let first = eps.first else { return nil }
        let series = s.series(id: first.seriesId) ?? first.series
        let profile = s.profiles.first { $0.id == series?.qualityProfileId }
        // The worst file of the season decides how far it is from the cutoff.
        let qualities = eps.compactMap { $0.episodeFile?.quality?.quality }
        let current = qualities.min { (profile?.rank(ofQuality: $0.id) ?? -1) < (profile?.rank(ofQuality: $1.id) ?? -1) }
        let sorted = eps.sorted { $0.episodeNumber < $1.episodeNumber }
        let subtitle = sorted.count == 1
            ? "\(sorted[0].code)" + (sorted[0].title.map { " · \($0)" } ?? "")
            : "\(first.seasonNumber == 0 ? "Specials" : "Season \(first.seasonNumber)") · \(sorted.count) episodes"
        let size = eps.reduce(Int64(0)) { $0 + ($1.episodeFile?.size ?? 0) }
        let posters = series.map { s.posterURLs($0, width: 200) } ?? []
        return make(id: "s\(s.config.id)-\(first.seriesId)-\(first.seasonNumber)",
                    media: .season(s, seriesId: first.seriesId, season: first.seasonNumber, episodeIds: sorted.map(\.id)),
                    instance: s.name, title: series?.title ?? "Series \(first.seriesId)", subtitle: subtitle, posters: posters,
                    profile: profile, current: current, size: size)
    }

    private func make(id: String, media: UpgradeCandidate.Media, instance: String, title: String, subtitle: String,
                      posters: [URL?], profile: ArrQualityProfile?, current: ArrQualityInfo?, size: Int64) -> UpgradeCandidate {
        let tier = profile?.cutoffTier
        let gap = profile?.tierGap(fromQuality: current?.id) ?? 0
        var hints = ArrQualityGain.hints(from: current, to: tier?.representative)
        if gap == 0, let score = profile?.cutoffFormatScore, score > 0 {
            hints = ["Custom format score below \(score)"]
        }
        return UpgradeCandidate(id: id, media: media, instance: instance, title: title, subtitle: subtitle, posterURLs: posters,
                                current: current, target: tier?.representative, targetName: tier?.name ?? "Cutoff",
                                profileName: profile?.name ?? "—", gap: gap, size: size, hints: hints)
    }
}

// MARK: - Row

private struct UpgradeRow: View {
    let candidate: UpgradeCandidate
    var showsInstance: Bool
    var search: () -> Void
    var interactive: () -> Void
    @State private var hovering = false

    var body: some View {
        let c = candidate
        let tint = QualityChip.color(c.target?.resolution)
        HStack(spacing: Space.m) {
            RemoteImage(c.posterURLs, pixelWidth: 160, symbol: c.kind == .radarr ? "film" : "tv")
                .frame(width: 60, height: 90)
                .clipShape(.rect(cornerRadius: Radius.thumbnail))
                .elevation(.raised, radius: Radius.thumbnail)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Image(systemName: c.kind.symbol).foregroundStyle(c.kind.tint)
                    Text(c.title).font(.headline).lineLimit(1)
                    if showsInstance { Pill(text: c.instance) }
                }
                if !c.subtitle.isEmpty { Text(c.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: Space.xs) {
                    QualityChip(name: c.current?.name ?? "Unknown", resolution: c.current?.resolution)
                    Image(systemName: "arrow.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(LinearGradient(colors: [QualityChip.color(c.current?.resolution), tint], startPoint: .leading, endPoint: .trailing))
                    QualityChip(name: c.targetName, resolution: c.target?.resolution, prominent: true)
                    GapMeter(gap: c.gap, tint: tint)
                }
                HStack(spacing: Space.xxs) {
                    ForEach(c.hints, id: \.self) { Pill(text: $0, color: tint, symbol: "sparkle") }
                }
            }
            Spacer(minLength: Space.s)
            VStack(alignment: .trailing, spacing: Space.xs) {
                Text(c.size > 0 ? c.size.byteString : "—").font(.callout.monospacedDigit().weight(.medium))
                Text(c.profileName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: Space.xs) {
                    Button(action: interactive) { Image(systemName: "person.fill.questionmark") }
                        .buttonStyle(.glass)
                        .help("Interactive search")
                    Button(action: search) { Label("Search", systemImage: "magnifyingglass") }
                        .buttonStyle(.glassProminent)
                        .tint(tint)
                }
            }
        }
        .padding(Space.s)
        .glassEffect(.regular.tint(tint.opacity(hovering ? 0.12 : 0.05)), in: .rect(cornerRadius: Radius.card))
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .contextMenu {
            Button("Automatic Search", systemImage: "magnifyingglass", action: search)
            Button("Interactive Search…", systemImage: "person.fill.questionmark", action: interactive)
        }
    }
}

/// Quality name in a capsule colored by resolution.
struct QualityChip: View {
    var name: String
    var resolution: Int?
    var prominent = false

    static func color(_ resolution: Int?) -> Color {
        switch resolution ?? 0 {
        case 2160...: .purple
        case 1080..<2160: .teal
        case 720..<1080: .blue
        case 1..<720: .orange
        default: .gray
        }
    }

    var body: some View {
        let color = Self.color(resolution)
        Text(name)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, Space.xs + 1)
            .padding(.vertical, Space.xxs)
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(color))
            .background(prominent ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.15)), in: .capsule)
    }
}

/// Little bar of segments, one per profile tier left to climb.
private struct GapMeter: View {
    var gap: Int
    var tint: Color
    var body: some View {
        if gap > 0 {
            HStack(spacing: Space.xxxs) {
                ForEach(0..<min(gap, 8), id: \.self) { i in
                    Capsule().fill(tint.opacity(0.35 + 0.65 * Double(i + 1) / Double(min(gap, 8))))
                        .frame(width: 9, height: 4)
                }
                Text(gap == 1 ? "+1 tier" : "+\(gap) tiers").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.leading, Space.xxs)
        }
    }
}
