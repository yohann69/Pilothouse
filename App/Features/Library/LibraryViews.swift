import SwiftUI
import PilothouseKit
import PilothouseUI

/// A library item from any source (today: Radarr/Sonarr fallback; M1 adds media servers).
struct LibraryItem: Identifiable, Hashable {
    enum Kind: Hashable { case movie, show }
    let id: String
    let kind: Kind
    let title: String
    let sortTitle: String
    let year: Int?
    let added: Date?
    let overview: String?
    let posters: [URL?]
    let backdrops: [URL?]
    let available: Bool
    let progress: Double?        // shows: episodes downloaded
    let badges: [String]
    let route: LibraryRoute

    static func == (a: LibraryItem, b: LibraryItem) -> Bool { a.id == b.id && a.progress == b.progress && a.available == b.available }
    func hash(into h: inout Hasher) { h.combine(id) }

    var subtitle: String {
        [year.map(String.init), kind == .movie ? "Movie" : "Show"].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Where a library item navigates to.
enum LibraryRoute: Hashable {
    case radarr(Int)
    case sonarr(Int)
}

@MainActor
enum LibrarySource {
    static func movies(_ app: AppModel) -> [LibraryItem] {
        guard let store = app.radarr else { return [] }
        return store.movies.compactMap { m in
            guard let id = m.id else { return nil }
            var badges: [String] = []
            if let res = m.movieFile?.quality?.quality?.resolution, res >= 2160 { badges.append("4K") }
            if let dr = m.movieFile?.mediaInfo?.videoDynamicRangeType, !dr.isEmpty { badges.append(dr.contains("DV") ? "DV" : "HDR") }
            return LibraryItem(id: "m\(id)", kind: .movie, title: m.title, sortTitle: m.sortKey, year: m.year, added: m.added,
                               overview: m.overview, posters: store.posterURLs(m, width: 500), backdrops: store.fanartURLs(m),
                               available: m.downloaded, progress: nil, badges: badges, route: .radarr(id))
        }
    }

    static func shows(_ app: AppModel) -> [LibraryItem] {
        guard let store = app.sonarr else { return [] }
        return store.series.compactMap { s in
            guard let id = s.id else { return nil }
            let have = s.statistics?.episodeFileCount ?? 0
            return LibraryItem(id: "s\(id)", kind: .show, title: s.title, sortTitle: s.sortKey, year: s.year, added: s.added,
                               overview: s.overview, posters: store.posterURLs(s, width: 500), backdrops: store.fanartURLs(s),
                               available: have > 0, progress: s.percent < 1 && s.percent > 0 ? s.percent : nil, badges: [], route: .sonarr(id))
        }
    }

    static func load(_ app: AppModel) async {
        async let a: Void = app.radarr?.load() ?? ()
        async let b: Void = app.sonarr?.load() ?? ()
        _ = await (a, b)
    }
}

/// Destination for library routes, shared by Home and Browse.
struct LibraryDestination: View {
    @Environment(AppModel.self) private var app
    let route: LibraryRoute
    var body: some View {
        switch route {
        case .radarr(let id):
            if let s = app.radarr { MovieDetailView(store: s, movieId: id) }
        case .sonarr(let id):
            if let s = app.sonarr { SeriesDetailView(store: s, seriesId: id) }
        }
    }
}

// MARK: - Home

struct LibraryHomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hero = HeroZoom()
    @State private var heroIndex = 0
    @State private var upcoming: [CalendarEntry] = []

    private var recent: [LibraryItem] {
        (LibrarySource.movies(app) + LibrarySource.shows(app)).filter(\.available)
            .sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
    }
    private var featured: [LibraryItem] { Array(recent.filter { $0.backdrops.contains { $0 != nil } }.prefix(6)) }

    var body: some View {
        NavigationStack(path: app.path(.home)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    if !featured.isEmpty { heroBanner }
                    if !downloading.isEmpty {
                        carousel("Downloading Now", items: downloading, landscape: false)
                    }
                    if !recent.isEmpty {
                        carousel("Recently Added", items: Array(recent.prefix(24)), landscape: false)
                    }
                    if !upcoming.isEmpty { comingSoon }
                    let missing = LibrarySource.movies(app).filter { !$0.available }
                    if !missing.isEmpty { carousel("On Its Way", items: Array(missing.prefix(24)), landscape: false) }
                }
                .padding(.bottom, Space.xxxl)
            }
            .ignoresSafeArea(edges: .top)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("Home")
            .navigationDestination(for: LibraryRoute.self) { route in
                LibraryDestination(route: route)
            }
            .overlay {
                if recent.isEmpty && (app.radarr?.state.isLoading ?? false || app.sonarr?.state.isLoading ?? false) {
                    LoadingView()
                } else if recent.isEmpty && upcoming.isEmpty && downloading.isEmpty {
                    ContentUnavailableView("Your library is empty", systemImage: "play.rectangle.on.rectangle",
                                           description: Text("Add a media server, or some movies and shows, to fill this space."))
                }
            }
        }
        .heroZoomContainer(hero)
        .task {
            await LibrarySource.load(app)
            upcoming = await loadUpcoming()
        }
        .task(id: featured.count) {
            // Gently cycle the hero; never under Reduce Motion.
            guard !reduceMotion, featured.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(9))
                withAnimation(Motion.gentle) { heroIndex = (heroIndex + 1) % max(1, featured.count) }
            }
        }
        .focusedSceneValue(\.refreshAction) { Task { await LibrarySource.load(app) } }
    }

    private var downloading: [LibraryItem] {
        // Movies/shows with an active queue entry get a live progress bar on their poster.
        []
    }

    // MARK: Hero

    private var heroBanner: some View {
        let item = featured[min(heroIndex, featured.count - 1)]
        return ZStack(alignment: .bottomLeading) {
            RemoteImage(item.backdrops, pixelWidth: 2400) { Rectangle().fill(.black) }
                .id(item.id)
                .transition(.opacity)
                .frame(height: 520)
                .frame(maxWidth: .infinity)
                .clipped()
                .backgroundExtensionEffect()
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.55), location: 0.7), .init(color: .black.opacity(0.9), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .leading) {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .center)
                }
            VStack(alignment: .leading, spacing: Space.s) {
                Text(item.kind == .movie ? "RECENTLY ADDED MOVIE" : "RECENTLY ADDED SHOW")
                    .font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(.white.opacity(0.75))
                Text(item.title)
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .shadow(radius: 8)
                if let o = item.overview, !o.isEmpty {
                    Text(o).font(.body).foregroundStyle(.white.opacity(0.85)).lineLimit(3).frame(maxWidth: 560, alignment: .leading)
                }
                GlassEffectContainer(spacing: Space.xs) {
                    HStack(spacing: Space.xs) {
                        NavigationLink(value: item.route) {
                            Label("Details", systemImage: "info.circle.fill").padding(.horizontal, Space.xs)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                        if featured.count > 1 {
                            HStack(spacing: 6) {
                                ForEach(featured.indices, id: \.self) { i in
                                    Capsule()
                                        .fill(i == heroIndex ? Color.white : .white.opacity(0.35))
                                        .frame(width: i == heroIndex ? 18 : 6, height: 6)
                                        .onTapGesture { withAnimation(Motion.snappy) { heroIndex = i } }
                                }
                            }
                            .padding(.horizontal, Space.s).padding(.vertical, 9)
                            .glassEffect(.clear, in: .capsule)
                            .accessibilityHidden(true)
                        }
                    }
                }
                .padding(.top, Space.xs)
            }
            .padding(.horizontal, Space.xxxl)
            .padding(.bottom, Space.xxxl)
        }
        .animation(Motion.gentle, value: heroIndex)
    }

    // MARK: Rows

    private func carousel(_ title: String, items: [LibraryItem], landscape: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            RowHeader(title, subtitle: "\(items.count)")
                .padding(.horizontal, Space.xxxl)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Space.l) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        HeroButton(urls: item.posters, state: hero) {
                            app.paths[.home, default: NavigationPath()].append(item.route)
                        } label: {
                            PosterCard(urls: item.posters, title: item.title, subtitle: item.subtitle, width: 168,
                                       symbol: item.kind == .movie ? "film" : "tv", progress: item.progress, dimmed: !item.available) {
                                if !item.badges.isEmpty { QualityBadges(item.badges) }
                            }
                        }
                        .staggeredAppear(index: i)
                        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                            content
                                .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.94)
                                .opacity(phase.isIdentity ? 1 : 0.75)
                        }
                    }
                }
                .padding(.horizontal, Space.xxxl)
                .padding(.vertical, Space.s)
            }
            .scrollClipDisabled()
        }
    }

    private var comingSoon: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            RowHeader("Coming Soon") {
                Button("Calendar") { app.selection = .calendar }.buttonStyle(.glass).controlSize(.small)
            }
            .padding(.horizontal, Space.xxxl)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Space.m) {
                    ForEach(upcoming.prefix(20)) { e in
                        HStack(spacing: Space.s) {
                            RemoteImage(e.poster, pixelWidth: 120, title: e.title).frame(width: 46, height: 69).clipShape(.rect(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)).uppercased())
                                    .font(.caption2.weight(.bold)).foregroundStyle(e.color)
                                Text(e.title).font(.callout.weight(.semibold)).lineLimit(1)
                                Text(e.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 170, alignment: .leading)
                        }
                        .padding(Space.s)
                        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
                    }
                }
                .padding(.horizontal, Space.xxxl)
                .padding(.vertical, Space.xxs)
            }
            .scrollClipDisabled()
        }
    }

    private func loadUpcoming() async -> [CalendarEntry] {
        let start = Calendar.current.startOfDay(for: .now), end = start.addingTimeInterval(30 * 86400)
        var out: [CalendarEntry] = []
        for s in app.allSonarr {
            for e in (try? await s.client.calendar(start: start, end: end, unmonitored: false)) ?? [] {
                guard let d = e.airDateUtc else { continue }
                out.append(CalendarEntry(id: "\(s.config.id)e\(e.id)", date: d, title: e.series?.title ?? "", subtitle: "\(e.code) · \(e.title ?? "")",
                                         kind: .episode(seriesId: e.seriesId), hasFile: e.hasFile ?? false, monitored: e.monitored,
                                         poster: e.series.map { s.posterURLs($0, width: 185) } ?? [], releaseType: nil, instance: s.config.id))
            }
        }
        for r in app.allRadarr {
            for m in (try? await r.client.calendar(start: start, end: end, unmonitored: false)) ?? [] {
                for (d, label) in [(m.digitalRelease, "Digital"), (m.physicalRelease, "Physical"), (m.inCinemas, "In cinemas")] {
                    if let d, d >= start, d <= end {
                        out.append(CalendarEntry(id: "\(r.config.id)m\(m.id ?? 0)\(label)", date: d, title: m.title, subtitle: label, kind: .movie(m.id ?? 0),
                                                 hasFile: m.downloaded, monitored: m.monitored ?? true, poster: r.posterURLs(m, width: 185), releaseType: label, instance: r.config.id))
                    }
                }
            }
        }
        return out.sorted { $0.date < $1.date }
    }
}

// MARK: - Browse (poster wall)

struct LibraryBrowseView: View {
    enum Kind { case movies, shows }
    let kind: Kind

    @Environment(AppModel.self) private var app
    @State private var hero = HeroZoom()
    @AppStorage("libraryPosterWidth") private var targetWidth: Double = 170
    @State private var filter = Filter.all
    @State private var sort = Sort.title
    @State private var search = ""
    @State private var pinchBase: Double?

    enum Filter: String, CaseIterable, Identifiable {
        case all, available, coming, inProgress
        var id: String { rawValue }
        var label: String {
            switch self { case .all: "All"; case .available: "Available"; case .coming: "On Its Way"; case .inProgress: "Incomplete" }
        }
    }
    enum Sort: String, CaseIterable, Identifiable {
        case title, added, year
        var id: String { rawValue }
        var label: String { switch self { case .title: "Title"; case .added: "Date Added"; case .year: "Year" } }
    }

    /// Poster sizes the pinch gesture snaps to.
    private static let sizes: [Double] = [110, 140, 170, 210, 260]

    private var section: Section { kind == .movies ? .browseMovies : .browseShows }

    private var items: [LibraryItem] {
        var list = kind == .movies ? LibrarySource.movies(app) : LibrarySource.shows(app)
        switch filter {
        case .all: break
        case .available: list = list.filter(\.available)
        case .coming: list = list.filter { !$0.available }
        case .inProgress: list = list.filter { $0.progress != nil }
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(q) } }
        switch sort {
        case .title: list.sort { $0.sortTitle.localizedStandardCompare($1.sortTitle) == .orderedAscending }
        case .added: list.sort { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
        case .year: list.sort { ($0.year ?? 0, $0.sortTitle) > ($1.year ?? 0, $1.sortTitle) }
        }
        return list
    }

    var body: some View {
        NavigationStack(path: app.path(section)) {
            GeometryReader { geo in
                let list = items
                let metrics = GridMetrics.fill(available: geo.size.width - Space.xxxl * 2 - 28, target: targetWidth, spacing: Space.l)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(metrics.width), spacing: Space.l), count: metrics.columns),
                                  alignment: .leading, spacing: Space.xl) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                                HeroButton(urls: item.posters, state: hero) {
                                    app.paths[section, default: NavigationPath()].append(item.route)
                                } label: {
                                    PosterCard(urls: item.posters, title: item.title, subtitle: item.subtitle, width: metrics.width,
                                               symbol: kind == .movies ? "film" : "tv", progress: item.progress, dimmed: !item.available) {
                                        if !item.badges.isEmpty { QualityBadges(item.badges) }
                                    }
                                }
                                .id(item.id)
                                .staggeredAppear(index: i % 24, enabled: i < 48)
                            }
                        }
                        .padding(.horizontal, Space.xxxl)
                        .padding(.vertical, Space.xl)
                        .animation(Motion.smooth, value: metrics.columns)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .overlay(alignment: .trailing) {
                        if sort == .title && list.count > 30 {
                            AlphabetScrubber(letters: letters(list)) { letter in
                                if let target = list.first(where: { firstLetter($0.sortTitle) == letter }) {
                                    withAnimation(Motion.smooth) { proxy.scrollTo(target.id, anchor: .top) }
                                }
                            }
                            .padding(.trailing, Space.xxs)
                        }
                    }
                    .simultaneousGesture(
                        MagnifyGesture()
                            .onChanged { v in
                                let base = pinchBase ?? targetWidth
                                pinchBase = base
                                let proposed = base * v.magnification
                                if let snapped = Self.sizes.min(by: { abs($0 - proposed) < abs($1 - proposed) }), snapped != targetWidth {
                                    withAnimation(Motion.snappy) { targetWidth = snapped }
                                    Haptics.snap()
                                }
                            }
                            .onEnded { _ in pinchBase = nil }
                    )
                }
                .overlay {
                    if list.isEmpty {
                        if (kind == .movies ? app.radarr?.state.isLoading : app.sonarr?.state.isLoading) == true {
                            LoadingView()
                        } else {
                            ContentUnavailableView.search(text: search)
                        }
                    }
                }
            }
            .navigationTitle(kind == .movies ? "Movies" : "Shows")
            .navigationSubtitle("\(items.count) titles")
            .searchable(text: $search, placement: .toolbar, prompt: kind == .movies ? "Search movies" : "Search shows")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: Space.xxs) {
                        ForEach(Filter.allCases.filter { kind == .shows || $0 != .inProgress }) { f in
                            GlassChip(f.label, selected: filter == f) { withAnimation(Motion.snappy) { filter = f } }
                        }
                    }
                }
                ToolbarItem {
                    Menu {
                        Picker("Sort By", selection: $sort) { ForEach(Sort.allCases) { Text($0.label).tag($0) } }.pickerStyle(.inline)
                        Divider()
                        Picker("Poster Size", selection: $targetWidth) {
                            Text("Small").tag(140.0); Text("Medium").tag(170.0); Text("Large").tag(210.0); Text("Extra Large").tag(260.0)
                        }
                        .pickerStyle(.inline)
                    } label: { Label("Sort and Size", systemImage: "arrow.up.arrow.down") }
                }
            }
            .navigationDestination(for: LibraryRoute.self) { route in
                LibraryDestination(route: route)
            }
        }
        .heroZoomContainer(hero)
        .task { await LibrarySource.load(app) }
        .focusedSceneValue(\.refreshAction) { Task { await LibrarySource.load(app) } }
    }

    private func firstLetter(_ s: String) -> String {
        guard let c = s.uppercased().first else { return "#" }
        return c.isLetter ? String(c) : "#"
    }

    private func letters(_ list: [LibraryItem]) -> [String] {
        var seen: [String] = []
        for i in list { let l = firstLetter(i.sortTitle); if seen.last != l && !seen.contains(l) { seen.append(l) } }
        return seen
    }
}

/// Vertical A–Z index. Click or drag to jump; the active letter magnifies.
struct AlphabetScrubber: View {
    let letters: [String]
    let jump: (String) -> Void
    @State private var active: String?

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                ForEach(letters, id: \.self) { l in
                    Text(l)
                        .font(.system(size: active == l ? 13 : 9.5, weight: active == l ? .bold : .semibold))
                        .foregroundStyle(active == l ? Color.accentColor : .secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let idx = Int((v.location.y / max(1, geo.size.height)) * CGFloat(letters.count))
                    let l = letters[min(max(0, idx), letters.count - 1)]
                    if l != active { withAnimation(Motion.snappy) { active = l }; jump(l); Haptics.snap() }
                }
                .onEnded { _ in withAnimation(Motion.smooth) { active = nil } })
        }
        .frame(width: 22)
        .frame(maxHeight: min(CGFloat(letters.count) * 18, 520))
        .padding(.vertical, Space.xs)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement()
        .accessibilityLabel(Text("Alphabet index"))
    }
}
