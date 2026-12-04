import SwiftUI
import PilothouseKit
import PilothouseUI

/// Navigation to a media-server item (movie, show, season, episode, album, collection…).
struct MediaRoute: Hashable {
    let server: UUID
    let itemID: String
}

// MARK: - Library browser

struct MediaLibraryView: View {
    let ref: LibraryRef
    @Environment(AppModel.self) private var app
    @State private var hero = HeroZoom()
    @AppStorage("libraryPosterWidth") private var targetWidth: Double = 170
    @State private var items: [MSItem] = []
    @State private var total = 0
    @State private var state: LoadState = .idle
    @State private var query = MSQuery()
    @State private var search = ""
    @State private var genres: [String] = []
    @State private var loadingMore = false
    @State private var pinchBase: Double?

    private static let sizes: [Double] = [110, 140, 170, 210, 260]

    private var store: MediaServerStore? { app.mediaServer(ref.server) }
    private var library: MSLibrary? { store?.libraries.first { $0.id == ref.library } }
    private var isMusic: Bool { library?.type == .music }
    private var countNoun: String {
        guard isMusic else { return total == 1 ? "title" : "titles" }
        let level = query.musicLevel ?? (defaultAlbums ? .albums : .artists)
        let noun = level == .tracks ? "song" : level == .albums ? "album" : "artist"
        return total == 1 ? noun : noun + "s"
    }
    /// Jellyfin and Emby list albums by default, Plex lists artists.
    private var defaultAlbums: Bool { store?.config.kind != .plex }

    var body: some View {
        NavigationStack(path: app.path(.mediaLibrary)) {
            GeometryReader { geo in
                let shape: PosterCard<EmptyView>.Shape = isMusic ? .square : .poster
                let metrics = GridMetrics.fill(available: geo.size.width - Space.xxxl * 2, target: targetWidth, spacing: Space.l)
                if isMusic && query.musicLevel == .tracks, let store {
                    SongsTable(songs: items, store: store) { Task { await loadMore() } }
                } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(metrics.width), spacing: Space.l), count: metrics.columns),
                              alignment: .leading, spacing: Space.xl) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            tile(item, index: i, width: metrics.width, shape: shape)
                        }
                    }
                    .padding(.horizontal, Space.xxxl)
                    .padding(.vertical, Space.xl)
                    .animation(Motion.smooth, value: metrics.columns)
                    if loadingMore { ProgressView().padding() }
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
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
                .overlay {
                    if items.isEmpty {
                        if let e = state.error { ErrorView(message: e) { Task { await reload() } } }
                        else if state.isLoading || state == .idle { LoadingView() }
                        else { ContentUnavailableView("Nothing Here", systemImage: "rectangle.stack", description: Text("No titles match these filters.")) }
                    }
                }
                }
            }
            .navigationTitle(library?.title ?? "Library")
            .navigationSubtitle(total > 0 ? "\(total) \(countNoun)" : "")
            .searchable(text: $search, placement: .toolbar, prompt: "Search \(library?.title ?? "library")")
            .toolbar { toolbar }
            .navigationDestination(for: MediaRoute.self) { MediaTitleView(route: $0) }
        }
        .heroZoomContainer(hero)
        .task(id: "\(ref.server)-\(ref.library)-\(query.hashValue)-\(search)") {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            if Task.isCancelled { return }
            await reload()
        }
        .task(id: ref.library) { genres = (try? await store?.provider.genres(in: ref.library)) ?? [] }
        .focusedSceneValue(\.refreshAction) { Task { await reload() } }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: Space.xxs) {
                if isMusic {
                    GlassChip("Artists", symbol: "music.mic", selected: (query.musicLevel ?? .artists) == .artists && !defaultAlbums) { query.musicLevel = .artists }
                    GlassChip("Albums", symbol: "square.stack", selected: query.musicLevel == .albums || (query.musicLevel == nil && defaultAlbums)) { query.musicLevel = .albums }
                    GlassChip("Songs", symbol: "music.note", selected: query.musicLevel == .tracks) { query.musicLevel = .tracks }
                } else {
                    GlassChip("All", selected: !query.unwatchedOnly && !query.inProgressOnly) {
                        query.unwatchedOnly = false; query.inProgressOnly = false
                    }
                }
                if !isMusic {
                    GlassChip("Unwatched", symbol: "circle", selected: query.unwatchedOnly) { query.unwatchedOnly.toggle(); query.inProgressOnly = false }
                    GlassChip("In Progress", symbol: "circle.lefthalf.filled", selected: query.inProgressOnly) { query.inProgressOnly.toggle(); query.unwatchedOnly = false }
                    GlassChip("4K", selected: query.resolution == "4k") { query.resolution = query.resolution == "4k" ? nil : "4k" }
                    GlassChip("HDR", selected: query.hdrOnly) { query.hdrOnly.toggle() }
                }
            }
        }
        ToolbarItem {
            Menu {
                Picker("Sort By", selection: $query.sort) {
                    Text("Title").tag(MSQuery.Sort.title)
                    Text("Date Added").tag(MSQuery.Sort.added)
                    Text("Release Date").tag(MSQuery.Sort.released)
                    Text("Rating").tag(MSQuery.Sort.rating)
                    Text("Last Watched").tag(MSQuery.Sort.lastViewed)
                    Text("Duration").tag(MSQuery.Sort.duration)
                    Text("Random").tag(MSQuery.Sort.random)
                }
                .pickerStyle(.inline)
                Picker("Order", selection: $query.ascending) { Text("Ascending").tag(true); Text("Descending").tag(false) }.pickerStyle(.inline)
                if !genres.isEmpty {
                    Divider()
                    Picker("Genre", selection: $query.genre) {
                        Text("All Genres").tag(String?.none)
                        ForEach(genres, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
                Divider()
                Picker("Decade", selection: $query.decade) {
                    Text("Any Decade").tag(Int?.none)
                    ForEach(Array(stride(from: 2020, through: 1950, by: -10)), id: \.self) { Text("\(String($0))s").tag(Optional($0)) }
                }
            } label: { Label("Sort and Filter", systemImage: "line.3.horizontal.decrease.circle") }
        }
    }

    private func tile(_ item: MSItem, index i: Int, width: CGFloat, shape: PosterCard<EmptyView>.Shape) -> some View {
        let urls: [URL?] = store?.poster(item, width: Int(width * 2)) ?? []
        let symbol = isMusic ? "music.note" : (item.kind == .show ? "tv" : "film")
        let cardShape: PosterCard<MediaBadges>.Shape = shape == .square ? .square : .poster
        return HeroButton(urls: urls, state: hero) {
            if item.kind == .track, let store {
                MusicPlayer.shared.play(items, startAt: i, from: store)
            } else {
                app.paths[.mediaLibrary, default: NavigationPath()].append(MediaRoute(server: ref.server, itemID: item.id))
            }
        } label: {
            PosterCard(urls: urls, title: item.title, subtitle: subtitle(item), width: width, shape: cardShape,
                       symbol: symbol, progress: item.progress) { MediaBadges(item: item) }
        }
        .modifier(MusicHoverPlay(item: item, store: isMusic ? store : nil, size: width))
        .contextMenu { MediaItemMenu(server: ref.server, item: item) { await reload() } }
        .staggeredAppear(index: i % 24, enabled: i < 48)
        .onAppear { if i >= items.count - 12 { Task { await loadMore() } } }
    }

    private func subtitle(_ i: MSItem) -> String? {
        switch i.kind {
        case .show: return i.leafCount.map { "\($0) episodes" } ?? i.year.map(String.init)
        case .album, .artist: return i.parentTitle ?? i.year.map(String.init)
        case .track: return [i.grandparentTitle, i.parentTitle].compactMap { $0 }.joined(separator: " — ")
        default: return i.year.map(String.init)
        }
    }

    private func reload() async {
        guard let store else { return }
        var q = query
        q.offset = 0
        q.search = search.isEmpty ? nil : search
        if items.isEmpty { state = .loading }
        do {
            let page = try await store.provider.items(in: ref.library, query: q)
            withAnimation(Motion.smooth) { items = page.items }
            total = page.total
            state = .loaded
            store.registerInGraph(page.items)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func loadMore() async {
        guard let store, !loadingMore, items.count < total else { return }
        loadingMore = true
        defer { loadingMore = false }
        var q = query
        q.offset = items.count
        q.search = search.isEmpty ? nil : search
        if let page = try? await store.provider.items(in: ref.library, query: q) {
            let seen = Set(items.map(\.id))
            items += page.items.filter { !seen.contains($0.id) }
            store.registerInGraph(page.items)
        }
    }
}

/// 4K / HDR / DV / Atmos and watched badges for a media item.
struct MediaBadges: View {
    let item: MSItem
    var body: some View {
        let m = item.media.first
        var labels: [String] = []
        if let r = m?.resolutionLabel, r == "4K" { labels.append("4K") }
        if let dr = m?.dynamicRange, dr != .sdr { labels.append(dr == .dolbyVision ? "DV" : dr == .hlg ? "HLG" : "HDR") }
        if m?.hasAtmos == true { labels.append("ATMOS") }
        return HStack(spacing: 4) {
            if !labels.isEmpty { QualityBadges(labels) }
            if item.kind == .show, let leaf = item.leafCount, let viewed = item.viewedLeafCount, leaf > viewed, viewed >= 0 {
                Text("\(leaf - viewed)")
                    .font(.system(size: 10, weight: .heavy).monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .foregroundStyle(.white)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.6)), in: .capsule)
                    .help("\(leaf - viewed) unwatched")
            } else if item.isWatched && item.kind != .album && item.kind != .artist {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .black))
                    .foregroundStyle(.white)
                    .padding(5)
                    .glassEffect(.regular.tint(.green.opacity(0.6)), in: .circle)
                    .help("Watched")
            }
        }
    }
}

/// Context menu shared by every media-item tile.
struct MediaItemMenu: View {
    let server: UUID
    let item: MSItem
    var changed: () async -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        if let store = app.mediaServer(server) {
            if [.album, .artist, .track].contains(item.kind) {
                MusicMenu(item: item, store: store)
                Divider()
            }
            if [.movie, .episode, .video].contains(item.kind) {
                Button(item.resumePosition != nil ? "Resume" : "Play", systemImage: "play.fill") { app.play(item, server: server) }
                if item.resumePosition != nil {
                    Button("Play from Beginning", systemImage: "backward.end.fill") { app.play(item, server: server, fromStart: true) }
                }
                Divider()
            }
            Button(item.isWatched ? "Mark as Unwatched" : "Mark as Watched", systemImage: item.isWatched ? "eye.slash" : "eye") {
                app.run(item.isWatched ? "Marked unwatched" : "Marked watched") {
                    try await store.provider.setWatched(item.id, watched: !item.isWatched)
                    await changed()
                }
            }
            Button("Refresh Metadata", systemImage: "arrow.clockwise") {
                app.run("Refreshing metadata") { try await store.provider.refreshMetadata(item.id) }
            }
            Divider()
            if let tmdb = item.ids.tmdb {
                Button("Open on TMDB") { openWeb("https://www.themoviedb.org/\(item.kind == .show ? "tv" : "movie")/\(tmdb)") }
            }
            if let imdb = item.ids.imdb { Button("Open on IMDb") { openWeb("https://www.imdb.com/title/\(imdb)") } }
            if let tmdb = item.ids.tmdb, item.kind == .movie {
                Button("Copy Pilothouse Link") { copyToPasteboard(DeepLink.movie(tmdb: tmdb).url.absoluteString) }
            }
        }
    }
}

// MARK: - Title page

/// The shared title page: immersive hero, logo, play/resume, versions and tracks, seasons strip,
/// cast, extras, related. In Manage mode it also shows the linked services.
struct MediaTitleView: View {
    let route: MediaRoute
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var item: MSItem?
    @State private var children: [MSItem] = []
    @State private var seasonEpisodes: [MSItem] = []
    @State private var selectedSeason: String?
    @State private var related: [MSItem] = []
    @State private var extras: [MSItem] = []
    @State private var error: String?
    @State private var palette: ArtworkPalette?
    @State private var mediaIndex = 0
    @State private var audioID: String?
    @State private var subtitleID: String?
    @State private var showFileInfo = false
    @State private var scroll: CGFloat = 0
    @State private var hoveredTrack: String?

    private var store: MediaServerStore? { app.mediaServer(route.server) }

    var body: some View {
        Group {
            Group {
                if let item { page(item) }
                else if let error { ErrorView(message: error) { Task { await load() } } }
                else { LoadingView() }
            }
            .task(id: route.itemID) { await load() }
            .focusedSceneValue(\.refreshAction) { Task { await load() } }
        }
        .pageEntrance()   // rises into place when pushed
    }

    private func load() async {
        guard let store else { return }
        do {
            let i = try await store.provider.item(route.itemID)
            withAnimation(Motion.gentle) { item = i }
            error = nil
            let part = i.media.first?.parts.first
            audioID = part?.audio.first { $0.isSelected }?.id ?? part?.audio.first { $0.isDefault }?.id ?? part?.audio.first?.id
            subtitleID = part?.subtitles.first { $0.isSelected }?.id
            async let kids: [MSItem] = (i.kind == .show || i.kind == .season || i.kind == .album || i.kind == .artist || i.kind == .collection || i.kind == .playlist)
                ? ((try? await store.provider.children(of: i.id)) ?? []) : []
            async let rel: [MSItem] = (try? await store.provider.related(to: i.id)) ?? []
            async let ext: [MSItem] = (try? await store.provider.extras(of: i.id)) ?? []
            let (k, r, e) = await (kids, rel, ext)
            withAnimation(Motion.smooth) { children = k; related = r; extras = e }
            if i.kind == .show {
                let season = k.first { ($0.viewedLeafCount ?? 0) < ($0.leafCount ?? 0) && ($0.index ?? 0) > 0 } ?? k.first { ($0.index ?? 0) > 0 } ?? k.first
                if let season { await selectSeason(season.id) }
            }
            store.registerInGraph([i])
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func selectSeason(_ id: String) async {
        selectedSeason = id
        let eps = (try? await store?.provider.children(of: id)) ?? []
        withAnimation(Motion.smooth) { seasonEpisodes = eps }
    }

    // MARK: Layout

    private func page(_ i: MSItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if isMusic(i) { musicHeader(i) } else { hero(i) }
                VStack(alignment: .leading, spacing: Space.xxl) {
                    if let s = i.summary, !s.isEmpty {
                        Text(s).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: 760, alignment: .leading)
                            .staggeredAppear(index: 2)
                    }
                    if i.kind == .show, !children.isEmpty { seasonsSection(i) }
                    if [.season, .album, .collection, .playlist, .artist].contains(i.kind), !children.isEmpty { childrenGrid(i) }
                    if !i.cast.isEmpty { castRow(i) }
                    if !extras.isEmpty { mediaRow("Extras", extras, landscape: true) }
                    if !related.isEmpty { mediaRow("More Like This", related, landscape: false) }
                    if !i.media.isEmpty { fileInfo(i) }
                }
                .padding(.horizontal, Space.xxxl)
                .padding(.vertical, Space.xl)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(nsColor: .windowBackgroundColor))   // the page it was pushed over must not show through
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in scroll = y }
        .navigationTitle(scroll > 380 ? i.title : "")
        .tint(palette?.vibrant)
    }

    private func isMusic(_ i: MSItem) -> Bool {
        i.kind == .album || i.kind == .artist || (i.kind == .playlist && children.contains { $0.kind == .track })
    }

    /// Music pages: the cover (round for an artist) over its own blurred light, instead of a backdrop hero.
    private func musicHeader(_ i: MSItem) -> some View {
        let cover = store?.cover(i, width: 800) ?? []
        let songs = children.filter { $0.kind == .track }
        let total = songs.compactMap(\.duration).reduce(0, +)
        var meta: [String] = []
        if let y = i.year { meta.append(String(y)) }
        if i.kind == .artist { meta.append("\(children.count) album\(children.count == 1 ? "" : "s")") }
        if !songs.isEmpty { meta.append("\(songs.count) song\(songs.count == 1 ? "" : "s")") }
        if total > 0 { meta.append(Duration.seconds(total).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))) }
        meta += i.genres.prefix(2)
        return ZStack(alignment: .bottomLeading) {
            RemoteImage(cover, pixelWidth: 300, onPalette: { p in withAnimation(Motion.gentle) { palette = p } }) {
                Rectangle().fill(palette?.dominant ?? Color(nsColor: .windowBackgroundColor))
            }
            .frame(height: 400).frame(maxWidth: .infinity).clipped()
            .blur(radius: 70).saturation(1.4).opacity(0.75)
            .overlay {
                LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor)], startPoint: .top, endPoint: .bottom)
            }
            HStack(alignment: .bottom, spacing: Space.xl) {
                Group {
                    if i.kind == .artist {
                        // A round photo would cut the generated title, so artists get a plain icon.
                        RemoteImage(cover, pixelWidth: 800, symbol: "music.mic", title: nil)
                    } else {
                        RemoteImage(cover, pixelWidth: 800) { GeneratedArtwork(title: i.title, symbol: "music.note") }
                    }
                }
                .frame(width: 230, height: 230)
                .clipShape(i.kind == .artist ? AnyShape(Circle()) : AnyShape(.rect(cornerRadius: 12)))
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                .hoverTilt(maxAngle: 5, cornerRadius: i.kind == .artist ? 115 : 12, lift: 1.02)
                .staggeredAppear(index: 0)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(i.kind == .artist ? "Artist" : i.kind == .playlist ? "Playlist" : (i.year.map { _ in "Album" } ?? "Album"))
                        .font(.caption.weight(.bold)).textCase(.uppercase).foregroundStyle(.secondary)
                    Text(i.title).font(.system(size: 40, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                    if i.kind == .album, let artist = i.parentTitle {
                        if let id = i.parentID {
                            Button(artist) { open(id) }.buttonStyle(.link).font(.title3.weight(.semibold))
                        } else {
                            Text(artist).font(.title3.weight(.semibold))
                        }
                    }
                    Text(meta.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                    actionBar(i).padding(.top, Space.xs)
                }
                .staggeredAppear(index: 1)
            }
            .padding(.horizontal, Space.xxxl)
            .padding(.bottom, Space.l)
            .padding(.top, 90)
        }
    }

    private func open(_ id: String) {
        app.paths[app.selection ?? .home, default: NavigationPath()].append(MediaRoute(server: route.server, itemID: id))
    }

    private func hero(_ i: MSItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(store?.backdrop(i) ?? [], pixelWidth: 2400, onPalette: { p in withAnimation(Motion.gentle) { palette = p } }) {
                Rectangle().fill(palette?.dominant ?? .black)
            }
            .frame(height: 560)
            .frame(maxWidth: .infinity)
            .clipped()
            // Parallax + fade as the page scrolls (static under Reduce Motion).
            .offset(y: reduceMotion ? 0 : max(0, scroll) * 0.45)
            .blur(radius: reduceMotion ? 0 : min(18, max(0, scroll) / 30))
            .backgroundExtensionEffect()
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .black.opacity(0.6), location: 0.7), .init(color: Color(nsColor: .windowBackgroundColor), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .leading, endPoint: .center)
            }

            VStack(alignment: .leading, spacing: Space.s) {
                if let logo = i.logo, let url = store?.image(logo, width: 900, height: 360) {
                    RemoteImage([url], contentMode: .fit, pixelWidth: 900) { titleText(i) }
                        .frame(maxWidth: 460, maxHeight: 150, alignment: .leading)
                        .shadow(color: .black.opacity(0.5), radius: 10)
                } else {
                    titleText(i)
                }
                metaLine(i).staggeredAppear(index: 0)
                actionBar(i).staggeredAppear(index: 1)
            }
            .padding(.horizontal, Space.xxxl)
            .padding(.bottom, Space.xl)
        }
    }

    private func titleText(_ i: MSItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if i.kind == .episode, let show = i.grandparentTitle {
                Text(show).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
            }
            Text(i.title).font(.system(size: 44, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6)
                .shadow(color: .black.opacity(0.5), radius: 8)
        }
    }

    private func metaLine(_ i: MSItem) -> some View {
        let m = i.media.indices.contains(mediaIndex) ? i.media[mediaIndex] : i.media.first
        return HStack(spacing: Space.xs) {
            if let code = i.episodeCode { Text(code).fontWeight(.semibold) }
            if let y = i.year { Text(String(y)) }
            if let d = i.duration { Text(Fmt.runtime(Int(d / 60)) ?? "") }
            if let c = i.contentRating, !c.isEmpty {
                Text(c).font(.caption.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.6)))
            }
            if let r = i.audienceRating, r > 0 { Label(String(format: "%.1f", r), systemImage: "star.fill").labelStyle(.titleAndIcon) }
            if let m {
                QualityBadges([m.resolutionLabel ?? "", m.dynamicRange == .sdr ? "" : (m.dynamicRange == .dolbyVision ? "DV" : m.dynamicRange.label), m.hasAtmos ? "ATMOS" : ""])
            }
            if !i.genres.isEmpty { Text(i.genres.prefix(3).joined(separator: " · ")).lineLimit(1) }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.white.opacity(0.9))
    }

    private func actionBar(_ i: MSItem) -> some View {
        let playable = [.movie, .episode, .video].contains(i.kind)
        let next = nextEpisode(i)
        let music = [.album, .artist, .playlist].contains(i.kind) && (i.kind != .playlist || children.contains { $0.kind == .track })
        return GlassEffectContainer(spacing: Space.xs) {
            HStack(spacing: Space.xs) {
                if music, let store {
                    Button { play(i, store: store, shuffled: false) } label: {
                        Label("Play", systemImage: "play.fill").font(.headline).padding(.horizontal, Space.s).padding(.vertical, 3)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large).keyboardShortcut(.return, modifiers: [])
                    Button { play(i, store: store, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle").padding(.vertical, 3) }
                        .buttonStyle(.glass).controlSize(.large)
                }
                if playable || next != nil {
                    let target = playable ? i : next!
                    Button {
                        app.play(target, server: route.server, mediaIndex: mediaIndex, audioStreamID: audioID, subtitleStreamID: subtitleID)
                    } label: {
                        Label(playLabel(target, isSelf: playable), systemImage: "play.fill")
                            .font(.headline)
                            .padding(.horizontal, Space.s)
                            .padding(.vertical, 3)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.return, modifiers: [])
                    if playable, i.resumePosition != nil {
                        Button { app.play(i, server: route.server, fromStart: true, mediaIndex: mediaIndex, audioStreamID: audioID, subtitleStreamID: subtitleID) } label: {
                            Image(systemName: "backward.end.fill")
                        }
                        .buttonStyle(.glass).controlSize(.large).help("Play from the beginning")
                    }
                }
                if playable, let part = (i.media.indices.contains(mediaIndex) ? i.media[mediaIndex] : i.media.first)?.parts.first {
                    trackMenus(i, part: part)
                }
                if !music {
                    Button {
                        app.run(i.isWatched ? "Marked unwatched" : "Marked watched") {
                            try await store?.provider.setWatched(i.id, watched: !i.isWatched)
                            await load()
                        }
                    } label: { Image(systemName: i.isWatched ? "checkmark.circle.fill" : "checkmark.circle") }
                        .buttonStyle(.glass).controlSize(.large)
                        .help(i.isWatched ? "Mark as unwatched" : "Mark as watched")
                }
                Menu {
                    MediaItemMenu(server: route.server, item: i) { await load() }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.glass).controlSize(.large).fixedSize()
            }
        }
    }

    /// Albums and playlists play their loaded songs; artists gather every album's songs.
    private func play(_ i: MSItem, store: MediaServerStore, shuffled: Bool) {
        if i.kind == .artist { MusicLibraries.play(i, in: store, shuffled: shuffled) }
        else { MusicPlayer.shared.play(children, from: store, shuffled: shuffled) }
    }

    private func playLabel(_ target: MSItem, isSelf: Bool) -> String {
        let prefix = (target.resumePosition ?? 0) > 0 ? "Resume" : "Play"
        if !isSelf, let code = target.episodeCode { return "\(prefix) \(code)" }
        if let r = target.resumePosition, r > 0, let d = target.duration { return "\(prefix) · \(Fmt.runtime(Int((d - r) / 60)) ?? "") left" }
        return prefix
    }

    /// For a show: the first in-progress or unwatched episode of the selected season.
    private func nextEpisode(_ i: MSItem) -> MSItem? {
        guard i.kind == .show || i.kind == .season else { return nil }
        return seasonEpisodes.first { $0.resumePosition != nil } ?? seasonEpisodes.first { !$0.isWatched } ?? seasonEpisodes.first
    }

    @ViewBuilder
    private func trackMenus(_ i: MSItem, part: MSPart) -> some View {
        if i.media.count > 1 {
            Menu {
                Picker("Version", selection: $mediaIndex) {
                    ForEach(i.media.indices, id: \.self) { idx in
                        let m = i.media[idx]
                        Text([m.name, m.resolutionLabel, m.videoCodec?.uppercased(), m.dynamicRange == .sdr ? nil : m.dynamicRange.label].compactMap { $0 }.joined(separator: " · ")).tag(idx)
                    }
                }
                .pickerStyle(.inline)
            } label: { Label("Version", systemImage: "square.stack") }
                .menuStyle(.button).buttonStyle(.glass).controlSize(.large).fixedSize()
        }
        if part.audio.count > 1 {
            Menu {
                Picker("Audio", selection: $audioID) {
                    ForEach(part.audio) { Text($0.displayTitle).tag(Optional($0.id)) }
                }
                .pickerStyle(.inline)
            } label: { Label("Audio", systemImage: "waveform") }
                .menuStyle(.button).buttonStyle(.glass).controlSize(.large).fixedSize()
                .help(part.audio.first { $0.id == audioID }?.displayTitle ?? "Audio track")
        }
        if !part.subtitles.isEmpty {
            Menu {
                Picker("Subtitles", selection: $subtitleID) {
                    Text("Off").tag(String?.none)
                    ForEach(part.subtitles) { s in
                        Text(s.displayTitle + (s.isForced ? " (Forced)" : "")).tag(Optional(s.id))
                    }
                }
                .pickerStyle(.inline)
            } label: { Label("Subtitles", systemImage: subtitleID == nil ? "captions.bubble" : "captions.bubble.fill") }
                .menuStyle(.button).buttonStyle(.glass).controlSize(.large).fixedSize()
                .help(part.subtitles.first { $0.id == subtitleID }?.displayTitle ?? "Subtitles off")
        }
    }

    // MARK: Seasons (film strip, VIZ-2)

    private func seasonsSection(_ show: MSItem) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: Space.xxs) {
                    HStack(spacing: Space.xxs) {
                        ForEach(children) { s in
                            GlassChip(s.title, selected: selectedSeason == s.id) { Task { await selectSeason(s.id) } }
                                .overlay(alignment: .bottom) {
                                    if let leaf = s.leafCount, leaf > 0 {
                                        Capsule().fill(Color.accentColor)
                                            .frame(width: 28 * CGFloat(Double(s.viewedLeafCount ?? 0) / Double(leaf)), height: 2)
                                            .offset(y: 3)
                                    }
                                }
                        }
                    }
                }
                .padding(.vertical, Space.xxs)
            }
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(alignment: .top, spacing: Space.m) {
                    ForEach(Array(seasonEpisodes.enumerated()), id: \.element.id) { idx, e in
                        EpisodeCard(episode: e, still: store?.still(e) ?? []) {
                            app.play(e, server: route.server)
                        } open: {
                            app.paths[app.selection ?? .home, default: NavigationPath()].append(MediaRoute(server: route.server, itemID: e.id))
                        }
                        .contextMenu { MediaItemMenu(server: route.server, item: e) { if let s = selectedSeason { await selectSeason(s) } } }
                        .staggeredAppear(index: idx)
                    }
                }
                .padding(.bottom, Space.s)
            }
            .scrollClipDisabled()
        }
    }

    private func playTrack(_ n: Int) {
        guard let store else { return }
        if children.indices.contains(n), children[n].kind == .track { MusicPlayer.shared.play(children, startAt: n, from: store) }
        else if children.indices.contains(n) { app.play(children[n], server: route.server) }
    }

    private func childrenGrid(_ i: MSItem) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            RowHeader(i.kind == .album ? "Tracks" : i.kind == .artist ? "Albums" : "Items", subtitle: "\(children.count)")
            if i.kind == .album || i.kind == .playlist {
                VStack(spacing: 0) {
                    ForEach(Array(children.enumerated()), id: \.element.id) { n, t in
                        let current = MusicPlayer.shared.current?.item.id == t.id
                        HStack {
                            ZStack {
                                if current { EqualizerBars(active: MusicPlayer.shared.isPlaying, color: .accentColor).frame(width: 14, height: 12) }
                                else if hoveredTrack == t.id {
                                    Button { playTrack(n) } label: { Image(systemName: "play.fill").font(.caption) }
                                        .buttonStyle(.borderless).accessibilityLabel("Play \(t.title)")
                                } else { Text(t.index.map(String.init) ?? "").font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                            }
                            .frame(width: 28, alignment: .trailing)
                            Text(t.title).lineLimit(1).fontWeight(current ? .semibold : .regular).foregroundStyle(current ? Color.accentColor : .primary)
                            if i.kind == .playlist, let a = t.grandparentTitle { Text(a).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer()
                            Text(t.duration.map { t.kind == .track ? Fmt.clock($0) : Fmt.duration(Int($0)) } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, Space.xs)
                        .padding(.horizontal, Space.xs)
                        .background(hoveredTrack == t.id ? Color.primary.opacity(0.06) : current ? Color.accentColor.opacity(0.08) : .clear,
                                    in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                        .onHover { h in hoveredTrack = h ? t.id : (hoveredTrack == t.id ? nil : hoveredTrack) }
                        .onTapGesture(count: 2) { playTrack(n) }
                        .contextMenu {
                            Button("Play", systemImage: "play") { playTrack(n) }
                            if let store {
                                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { MusicPlayer.shared.playNext([t], from: store) }
                                Button("Add to Queue", systemImage: "text.append") { MusicPlayer.shared.addToQueue([t], from: store) }
                            }
                        }
                        .accessibilityAction(named: "Play") { playTrack(n) }
                        Divider()
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: Space.l)], alignment: .leading, spacing: Space.xl) {
                    ForEach(children) { c in
                        Button { open(c.id) } label: {
                            PosterCard(urls: store?.poster(c) ?? [], title: c.title, subtitle: c.year.map(String.init), width: 150,
                                       shape: c.kind == .album ? .square : .poster, symbol: c.kind == .album ? "music.note" : "film",
                                       progress: c.kind == .album ? nil : c.progress) { MediaBadges(item: c) }
                        }
                        .buttonStyle(.plain)
                        .modifier(MusicHoverPlay(item: c, store: store, size: 150))
                        .contextMenu { MediaItemMenu(server: route.server, item: c) { await load() } }
                    }
                }
            }
        }
    }

    private func castRow(_ i: MSItem) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            RowHeader("Cast & Crew")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Space.m) {
                    ForEach(i.cast.prefix(30)) { p in
                        VStack(spacing: Space.xxs) {
                            RemoteImage([store?.image(p.thumb, width: 200, height: 200)], pixelWidth: 200, symbol: "person", title: nil)
                                .frame(width: 88, height: 88)
                                .clipShape(.circle)
                                .overlay(Circle().strokeBorder(.white.opacity(0.1)))
                                .hoverTilt(maxAngle: 4, cornerRadius: 44, lift: 1.05)
                            Text(p.name).font(.caption.weight(.semibold)).lineLimit(1)
                            if let r = p.role { Text(r).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        .frame(width: 100)
                    }
                }
                .padding(.vertical, Space.xs)
            }
            .scrollClipDisabled()
        }
    }

    private func mediaRow(_ title: String, _ items: [MSItem], landscape: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            RowHeader(title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Space.l) {
                    ForEach(items) { r in
                        Button {
                            if landscape { app.play(r, server: route.server) }
                            else { app.paths[app.selection ?? .home, default: NavigationPath()].append(MediaRoute(server: route.server, itemID: r.id)) }
                        } label: {
                            PosterCard(urls: landscape ? (store?.still(r) ?? []) : (store?.poster(r) ?? []), title: r.title,
                                       subtitle: r.year.map(String.init), width: landscape ? 240 : 140, shape: landscape ? .landscape : .poster,
                                       symbol: landscape ? "play.rectangle" : "film", progress: r.progress) { MediaBadges(item: r) }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, Space.xs)
            }
            .scrollClipDisabled()
        }
    }

    private func fileInfo(_ i: MSItem) -> some View {
        DisclosureGroup(isExpanded: $showFileInfo) {
            VStack(alignment: .leading, spacing: Space.s) {
                ForEach(i.media) { m in
                    ForEach(m.parts) { p in
                        VStack(alignment: .leading, spacing: Space.xs) {
                            if let f = p.file { Text(f).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2).truncationMode(.middle) }
                            FlowLayout(spacing: 6) {
                                Pill(text: (p.container ?? m.container ?? "?").uppercased(), color: .secondary)
                                if let s = p.size { Pill(text: s.byteString, color: .secondary, symbol: "internaldrive") }
                                if let b = m.bitrate { Pill(text: "\(b / 1000) Mbps", color: .secondary) }
                                ForEach(p.streams) { st in
                                    Pill(text: st.displayTitle, color: st.type == .video ? .blue : st.type == .audio ? .pink : .teal,
                                         symbol: st.type == .video ? "film" : st.type == .audio ? "speaker.wave.2" : "captions.bubble")
                                }
                            }
                        }
                        .padding(Space.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
                    }
                }
            }
            .padding(.top, Space.xs)
        } label: {
            Label("File Information", systemImage: "doc.text.magnifyingglass").font(.headline)
        }
    }
}

/// Episode card in the season film strip: still, number, title, progress, watched state.
struct EpisodeCard: View {
    let episode: MSItem
    let still: [URL?]
    let play: () -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ZStack {
                RemoteImage(still, pixelWidth: 640, symbol: "tv", title: episode.title)
                    .frame(width: 280, height: 158)
                    .clipShape(.rect(cornerRadius: Radius.thumbnail, style: .continuous))
                    .overlay(alignment: .bottom) {
                        if let p = episode.progress {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(.black.opacity(0.4))
                                    Rectangle().fill(Color.accentColor).frame(width: g.size.width * p)
                                }
                            }
                            .frame(height: 4)
                            .clipShape(.rect(bottomLeadingRadius: Radius.thumbnail, bottomTrailingRadius: Radius.thumbnail))
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if episode.isWatched {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .black)).foregroundStyle(.white)
                                .padding(5).glassEffect(.regular.tint(.green.opacity(0.6)), in: .circle).padding(Space.xs)
                        }
                    }
                if hovering {
                    Button(action: play) {
                        Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).padding(Space.m)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                    .help("Play")
                }
            }
            .hoverTilt(maxAngle: 3, cornerRadius: Radius.thumbnail, lift: 1.02)
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
            HStack(spacing: Space.xs) {
                Text("\(episode.index ?? 0)").font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(.secondary)
                Text(episode.title).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if let d = episode.duration { Text(Fmt.runtime(Int(d / 60)) ?? "").font(.caption).foregroundStyle(.secondary) }
            }
            if let s = episode.summary, !s.isEmpty {
                Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(width: 280)
        .contentShape(.rect)
        .onTapGesture(count: 2) { play() }
        .onTapGesture { open() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Play") { play() }
    }
}

// MARK: - Playback entry point (the full player arrives in M2)

extension AppModel {
    func play(_ item: MSItem, server: UUID, fromStart: Bool = false, mediaIndex: Int = 0,
              audioStreamID: String? = nil, subtitleStreamID: String? = nil) {
        if item.kind == .track, let store = mediaServer(server) {
            MusicPlayer.shared.play([item], from: store)
            return
        }
        PlaybackLauncher.launch(item: item, server: server, fromStart: fromStart, mediaIndex: mediaIndex,
                                audioStreamID: audioStreamID, subtitleStreamID: subtitleStreamID)
    }
}

@MainActor
enum PlaybackLauncher {
    /// Replaced by the player window in M2.
    static var handler: ((MSItem, UUID, Bool, Int, String?, String?) -> Void)?

    static func launch(item: MSItem, server: UUID, fromStart: Bool, mediaIndex: Int, audioStreamID: String?, subtitleStreamID: String?) {
        if let handler { handler(item, server, fromStart, mediaIndex, audioStreamID, subtitleStreamID) }
        else { AppModel.shared.flash("Playback for “\(item.title)” is coming with the player.", .info) }
    }
}
