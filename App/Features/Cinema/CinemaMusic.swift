import SwiftUI
import PilothouseKit
import PilothouseUI

/// An album, artist or playlist page in Library mode.
struct MusicRef: Hashable {
    let item: MSItem
    let serverID: UUID
}

@MainActor
enum MusicLibraries {
    static func all(_ app: AppModel) -> [(store: MediaServerStore, library: MSLibrary)] {
        app.allMediaServers.flatMap { s in s.libraries.filter { $0.type == .music }.map { (s, $0) } }
    }
    static func store(_ app: AppModel, _ id: UUID) -> MediaServerStore? { app.allMediaServers.first { $0.config.id == id } }

    static func fetch(_ s: MediaServerStore, _ lib: MSLibrary, _ level: MSQuery.MusicLevel, sort: MSQuery.Sort,
                      ascending: Bool = false, limit: Int = 30) async -> [MSItem] {
        var q = MSQuery()
        q.musicLevel = level; q.sort = sort; q.ascending = ascending; q.limit = limit
        return (try? await s.provider.items(in: lib.id, query: q).items) ?? []
    }

    /// Every track of an album, artist or playlist, in order.
    static func tracks(of item: MSItem, in s: MediaServerStore) async -> [MSItem] {
        switch item.kind {
        case .track: return [item]
        case .artist:
            let albums = (try? await s.provider.children(of: item.id)) ?? []
            var out: [MSItem] = []
            for a in albums.prefix(20) { out += (try? await s.provider.children(of: a.id)) ?? [] }
            return out.filter { $0.kind == .track }
        default:
            return ((try? await s.provider.children(of: item.id)) ?? []).filter { $0.kind == .track }
        }
    }

    /// A radio from any song, album or artist: random songs of its genre (or of the whole library), the seed first.
    static func radio(from seed: MSItem, in s: MediaServerStore, excluding: Set<String> = []) async -> [MSItem] {
        guard let lib = s.libraries.first(where: { $0.id == seed.libraryID && $0.type == .music }) ?? s.libraries.first(where: { $0.type == .music }) else { return [] }
        var genre = seed.genres.first
        if genre == nil, seed.kind == .track, let album = seed.parentID { genre = (try? await s.provider.item(album))?.genres.first }
        if genre == nil, seed.kind != .track { genre = (try? await s.provider.item(seed.id))?.genres.first }
        var q = MSQuery()
        q.musicLevel = .tracks; q.sort = .random; q.limit = 60; q.genre = genre
        var songs = (try? await s.provider.items(in: lib.id, query: q).items) ?? []
        if songs.count < 10 { q.genre = nil; songs += (try? await s.provider.items(in: lib.id, query: q).items) ?? [] }
        var seen = excluding
        var out: [MSItem] = []
        if seed.kind == .track, !seen.contains(seed.id) { out.append(seed); seen.insert(seed.id) }
        for t in songs where t.kind == .track && seen.insert(t.id).inserted { out.append(t) }
        return out
    }

    static func startRadio(from seed: MSItem, in s: MediaServerStore) {
        Task {
            let songs = await radio(from: seed, in: s)
            guard !songs.isEmpty else { return }
            MusicPlayer.shared.play(songs, from: s)
        }
    }

    /// Random songs of one genre.
    static func mix(_ genre: String, in s: MediaServerStore, library: MSLibrary) async -> [MSItem] {
        var q = MSQuery()
        q.musicLevel = .tracks; q.sort = .random; q.limit = 80; q.genre = genre
        return ((try? await s.provider.items(in: library.id, query: q).items) ?? []).filter { $0.kind == .track }
    }

    static func play(_ item: MSItem, in s: MediaServerStore, shuffled: Bool = false) {
        Task {
            let t = await tracks(of: item, in: s)
            MusicPlayer.shared.play(t, from: s, shuffled: shuffled)
        }
    }
}

// MARK: - Music home

struct CinemaMusic: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var recent: [MSItem] = []
    @State private var played: [MSItem] = []
    @State private var artists: [MSItem] = []
    @State private var discover: [MSItem] = []
    @State private var server: MediaServerStore?
    @State private var featured = 0
    @State private var loaded = false
    @State private var query = ""
    @State private var genres: [String] = []
    @State private var because: (album: MSItem, similar: [MSItem])?
    @State private var library: MSLibrary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 44) {
                if let s = server {
                    MusicSearchField(text: $query).padding(.horizontal, 64).padding(.top, 78).padding(.bottom, -20)
                }
                if let s = server, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    MusicSearchResults(query: query, store: s)
                } else if let s = server, !recent.isEmpty {
                    MusicHero(albums: Array(recent.prefix(6)), store: s, index: $featured)
                    if !genres.isEmpty, let lib = library { MixShelf(genres: genres, store: s, library: lib) }
                    MusicShelf(title: "Recently Added", items: recent, store: s)
                    if !played.isEmpty { MusicShelf(title: "Recently Played", items: played, store: s) }
                    if let b = because, !b.similar.isEmpty {
                        MusicShelf(title: "Because You Played", subtitle: b.album.title, items: b.similar, store: s)
                    }
                    if !artists.isEmpty { ArtistShelf(artists: artists, store: s) }
                    if !discover.isEmpty { MusicShelf(title: "Rediscover", subtitle: "From your collection", items: discover, store: s) }
                } else if loaded {
                    ContentUnavailableView("No Music Yet", systemImage: "music.note",
                                           description: Text("Add a music library to Plex, Jellyfin or Emby and it will appear here."))
                        .foregroundStyle(Cinema.mist).frame(maxWidth: .infinity).padding(.top, 200)
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 260)
                }
            }
            .padding(.bottom, 140)
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 40 } action: { _, v in cinema.scrolled = v }
        .task { await load() }
    }

    private func load() async {
        if MusicLibraries.all(app).isEmpty { await CinemaLoader.refresh(app) }   // servers may still be loading
        guard let (s, lib) = MusicLibraries.all(app).first else { loaded = true; return }
        server = s
        library = lib
        async let g = (try? await s.provider.genres(in: lib.id)) ?? []
        async let r = MusicLibraries.fetch(s, lib, .albums, sort: .added)
        async let p = MusicLibraries.fetch(s, lib, .albums, sort: .lastViewed)
        async let a = MusicLibraries.fetch(s, lib, .artists, sort: .random, limit: 24)
        async let d = MusicLibraries.fetch(s, lib, .albums, sort: .random, limit: 24)
        let (rr, pp, aa, dd, gg) = await (r, p, a, d, g)
        #if DEBUG
        // Screenshot automation: PILOTHOUSE_MUSIC=search:<text> | play:<text> (plays the first song found, opens Now Playing).
        if let cmd = ProcessInfo.processInfo.environment["PILOTHOUSE_MUSIC"], let colon = cmd.firstIndex(of: ":") {
            let text = String(cmd[cmd.index(after: colon)...])
            if cmd.hasPrefix("search") { query = text }
            if cmd.hasPrefix("play"), let t = ((try? await s.provider.search(text, limit: 10)) ?? []).first(where: { $0.kind == .track }) {
                MusicPlayer.shared.play([t], from: s)
                try? await Task.sleep(for: .seconds(1))
                withAnimation(Cinema.glide) { MusicPlayer.shared.expanded = true }
            }
        }
        #endif
        let lastPlayed = pp.first { $0.lastViewedAt != nil }
        var similar: [MSItem] = []
        if let lp = lastPlayed { similar = ((try? await s.provider.related(to: lp.id)) ?? []).filter { $0.kind == .album } }
        withAnimation(Cinema.reveal) {
            genres = Array(gg.prefix(10))
            because = lastPlayed.map { ($0, similar) }
            recent = rr
            played = pp.filter { $0.lastViewedAt != nil }
            artists = aa
            discover = dd
            loaded = true
        }
    }
}

/// The big featured album: blurred cover wash, the sleeve, its record sliding out, and play buttons.
private struct MusicHero: View {
    let albums: [MSItem]
    let store: MediaServerStore
    @Binding var index: Int
    @Environment(CinemaState.self) private var cinema
    @State private var tint: Color = Cinema.ember
    @State private var out = false

    var body: some View {
        let album = albums[min(index, albums.count - 1)]
        let cover = MusicPlayer.shared.coverURL(album, store: store, width: 900)
        ZStack(alignment: .bottomLeading) {
            RemoteImage([cover], pixelWidth: 300) { Cinema.ink }
                .frame(maxWidth: .infinity).frame(height: 560).clipped()
                .blur(radius: 70).saturation(1.4).opacity(0.75)
                .overlay(LinearGradient(colors: [.clear, Cinema.ink], startPoint: .center, endPoint: .bottom))
                .id("wash" + album.id)
                .transition(.opacity)
            HStack(alignment: .bottom, spacing: 48) {
                ZStack {
                    Vinyl(cover: cover, spinning: out, size: 300)
                        .offset(x: out ? 150 : 0)
                        .animation(.spring(response: 0.9, dampingFraction: 0.75).delay(0.25), value: out)
                    RemoteImage([cover], pixelWidth: 900) { GeneratedArtwork(title: album.title, symbol: "music.note") }
                        .frame(width: 320, height: 320).clipShape(.rect(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.6), radius: 40, y: 24)
                }
                .frame(width: 480, height: 320, alignment: .leading)
                .onTapGesture { cinema.path.append(MusicRef(item: album, serverID: store.config.id)) }
                VStack(alignment: .leading, spacing: 12) {
                    Text("NEW IN YOUR COLLECTION").font(Cinema.eyebrow).foregroundStyle(tint)
                    Text(album.title).font(Cinema.display(48)).foregroundStyle(Cinema.paper).lineLimit(2)
                    Text([album.parentTitle, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 17, weight: .medium)).foregroundStyle(Cinema.mist)
                    HStack(spacing: 12) {
                        Button { MusicLibraries.play(album, in: store) } label: { Label("Play", systemImage: "play.fill") }
                            .buttonStyle(CinemaPrimaryButton())
                        Button { MusicLibraries.play(album, in: store, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                            .buttonStyle(CinemaSecondaryButton())
                    }
                    .padding(.top, 8)
                    HStack(spacing: 8) {
                        ForEach(albums.indices, id: \.self) { i in
                            Capsule().fill(i == index ? Cinema.paper : Cinema.faint)
                                .frame(width: i == index ? 22 : 7, height: 7)
                                .onTapGesture { select(i) }
                                .accessibilityLabel("Album \(i + 1) of \(albums.count)")
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                    .padding(.top, 10)
                }
                .padding(.bottom, 12)
            }
            .padding(.horizontal, 64).padding(.bottom, 20)
        }
        .frame(height: 560)
        .task(id: album.id) {
            out = false
            try? await Task.sleep(for: .milliseconds(200))
            out = true
            if let cover {
                _ = await ImagePipeline.shared.image(for: cover, pixelWidth: 900)
                if let p = ImagePipeline.shared.palette(for: cover) {
                    withAnimation(.easeInOut(duration: 0.8)) { tint = p.vibrant; cinema.ambient = p.vibrant.opacity(0.7) }
                }
            }
            try? await Task.sleep(for: .seconds(9))
            select((index + 1) % albums.count)
        }
    }

    private func select(_ i: Int) { withAnimation(.easeInOut(duration: 0.6)) { index = i } }
}

/// A row of albums; hovering one pulls its record out of the sleeve.
struct MusicShelf: View {
    let title: String
    var subtitle: String? = nil
    let items: [MSItem]
    let store: MediaServerStore

    var body: some View {
        Shelf(title: title, subtitle: subtitle) {
            ForEach(items) { a in AlbumCard(album: a, store: store) }
        }
    }
}

struct AlbumCard: View {
    let album: MSItem
    let store: MediaServerStore
    var size: CGFloat = 190
    @Environment(CinemaState.self) private var cinema
    @State private var hover = false

    var body: some View {
        let cover = MusicPlayer.shared.coverURL(album, store: store, width: 400)
        let playing = MusicPlayer.shared.current?.item.parentID == album.id
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .leading) {
                Vinyl(cover: cover, spinning: hover || (playing && MusicPlayer.shared.isPlaying), size: size * 0.92)
                    .offset(x: hover || playing ? size * 0.32 : 0)
                    .opacity(hover || playing ? 1 : 0)
                RemoteImage([cover], pixelWidth: 400) { GeneratedArtwork(title: album.title, symbol: "music.note") }
                    .frame(width: size, height: size).clipShape(.rect(cornerRadius: 5))
                    .overlay(alignment: .bottomTrailing) {
                        if hover {
                            Button { MusicLibraries.play(album, in: store) } label: { Image(systemName: "play.fill") }
                                .buttonStyle(CinemaIconButton(size: 40)).padding(10)
                                .transition(.scale.combined(with: .opacity))
                                .accessibilityLabel("Play \(album.title)")
                        }
                    }
                    .shadow(color: .black.opacity(hover ? 0.6 : 0.35), radius: hover ? 22 : 10, y: hover ? 14 : 6)
                    .rotation3DEffect(.degrees(hover ? -8 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            }
            .frame(width: size * (hover || playing ? 1.32 : 1), height: size, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1)
                Text([album.parentTitle, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(Cinema.faint).lineLimit(1)
            }
            .frame(width: size, alignment: .leading)
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.78), value: hover)
        .animation(.spring(response: 0.5, dampingFraction: 0.78), value: playing)
        .contentShape(.rect)
        .onHover { h in hover = h; if h { Sound.play(.tick) } }
        .onTapGesture { cinema.path.append(MusicRef(item: album, serverID: store.config.id)) }
        .contextMenu { MusicMenu(item: album, store: store) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(album.title), \(album.parentTitle ?? "")")
        .accessibilityAddTraits(.isButton)
    }
}

private struct ArtistShelf: View {
    let artists: [MSItem]
    let store: MediaServerStore
    @Environment(CinemaState.self) private var cinema
    var body: some View {
        Shelf(title: "Artists") {
            ForEach(artists) { a in
                ArtistBubble(artist: a, store: store) { cinema.path.append(MusicRef(item: a, serverID: store.config.id)) }
            }
        }
    }
}

struct ArtistBubble: View {
    let artist: MSItem
    let store: MediaServerStore
    var open: () -> Void
    @State private var hover = false
    var body: some View {
        VStack(spacing: 10) {
            RemoteImage([MusicPlayer.shared.coverURL(artist, store: store, width: 400)], pixelWidth: 400) { GeneratedArtwork(title: artist.title, symbol: "music.mic") }
                .frame(width: 150, height: 150).clipShape(.circle)
                .overlay(Circle().strokeBorder(hover ? Cinema.ember : .white.opacity(0.1), lineWidth: hover ? 3 : 1))
                .scaleEffect(hover ? 1.07 : 1)
                .shadow(color: (hover ? Cinema.ember : .black).opacity(0.4), radius: hover ? 24 : 8)
            Text(artist.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1).frame(width: 150)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: hover)
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .contextMenu { MusicMenu(item: artist, store: store) }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}

/// Play / Shuffle / Play Next / Add to Queue for any album, artist, playlist or track.
struct MusicMenu: View {
    let item: MSItem
    let store: MediaServerStore
    var body: some View {
        Button("Play", systemImage: "play") { MusicLibraries.play(item, in: store) }
        Button("Shuffle", systemImage: "shuffle") { MusicLibraries.play(item, in: store, shuffled: true) }
        Divider()
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            Task { MusicPlayer.shared.playNext(await MusicLibraries.tracks(of: item, in: store), from: store) }
        }
        Button("Add to Queue", systemImage: "text.append") {
            Task { MusicPlayer.shared.addToQueue(await MusicLibraries.tracks(of: item, in: store), from: store) }
        }
        Divider()
        Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { MusicLibraries.startRadio(from: item, in: store) }
    }
}

// MARK: - Album / playlist / artist page

struct MusicPage: View {
    let ref: MusicRef
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var item: MSItem?
    @State private var children: [MSItem] = []
    @State private var tint: (Color, Color) = (Cinema.ink, Cinema.ember)
    @State private var shown = false

    private var store: MediaServerStore? { MusicLibraries.store(app, ref.serverID) }
    private var isArtist: Bool { ref.item.kind == .artist }

    var body: some View {
        let i = item ?? ref.item
        let cover = MusicPlayer.shared.coverURL(i, store: store, width: 900)
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack(alignment: .bottom, spacing: 44) {
                    ZStack(alignment: .leading) {
                        if !isArtist {
                            Vinyl(cover: cover, spinning: MusicPlayer.shared.isPlaying && playingHere, size: 300)
                                .offset(x: shown ? 130 : 0)
                                .animation(.spring(response: 1, dampingFraction: 0.75).delay(0.35), value: shown)
                        }
                        RemoteImage([cover], pixelWidth: 900) { GeneratedArtwork(title: i.title, symbol: isArtist ? "music.mic" : "music.note") }
                            .frame(width: 320, height: 320)
                            .clipShape(isArtist ? AnyShape(Circle()) : AnyShape(.rect(cornerRadius: 6)))
                            .shadow(color: .black.opacity(0.6), radius: 40, y: 22)
                    }
                    .frame(width: isArtist ? 320 : 460, alignment: .leading)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(isArtist ? "ARTIST" : i.kind == .playlist ? "PLAYLIST" : "ALBUM").font(Cinema.eyebrow).foregroundStyle(tint.1)
                        Text(i.title).font(Cinema.display(52)).foregroundStyle(Cinema.paper).lineLimit(2).minimumScaleFactor(0.6)
                        if let artist = i.parentTitle, !isArtist {
                            Button(artist) { openArtist(of: i) }.buttonStyle(.plain)
                                .font(.system(size: 20, weight: .semibold)).foregroundStyle(Cinema.paper.opacity(0.85))
                        }
                        Text(meta(i)).font(.system(size: 14)).foregroundStyle(Cinema.mist)
                        HStack(spacing: 12) {
                            Button { play(shuffled: false) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(CinemaPrimaryButton())
                            Button { play(shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(CinemaSecondaryButton())
                            if let store {
                                Menu { MusicMenu(item: i, store: store) } label: { Image(systemName: "ellipsis") }
                                    .menuStyle(.button).buttonStyle(CinemaIconButton(size: 44)).menuIndicator(.hidden).fixedSize()
                                    .accessibilityLabel("More")
                            }
                        }
                        .padding(.top, 10)
                    }
                }
                .padding(.top, 120)
                .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 20)

                if let s = i.summary, !s.isEmpty {
                    Text(s).font(.system(size: 15)).foregroundStyle(Cinema.mist).lineLimit(5).frame(maxWidth: 760, alignment: .leading)
                }

                if isArtist, let store {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 30, alignment: .leading)], alignment: .leading, spacing: 34) {
                        ForEach(children) { AlbumCard(album: $0, store: store) }
                    }
                } else if let store {
                    TrackList(tracks: children, store: store, showArt: i.kind == .playlist)
                }
            }
            .padding(.horizontal, 64)
            .padding(.bottom, 160)
        }
        .scrollIndicators(.hidden)
        .background {
            LinearGradient(colors: [tint.0.opacity(0.85), tint.1.opacity(0.25), Cinema.ink], startPoint: .top, endPoint: .init(x: 0.5, y: 0.7))
                .ignoresSafeArea()
                .overlay(RemoteImage([cover], pixelWidth: 200) { Color.clear }.blur(radius: 90).opacity(0.35).ignoresSafeArea())
        }
        .task {
            withAnimation(Cinema.reveal) { shown = true }
            guard let store else { return }
            async let full = try? store.provider.item(ref.item.id)
            async let kids = try? store.provider.children(of: ref.item.id)
            let (f, k) = await (full, kids)
            withAnimation(Cinema.reveal) { item = f ?? ref.item; children = k ?? [] }
            if let cover {
                _ = await ImagePipeline.shared.image(for: cover, pixelWidth: 900)
                if let p = ImagePipeline.shared.palette(for: cover) {
                    withAnimation(.easeInOut(duration: 0.8)) { tint = (p.dominant, p.vibrant); cinema.ambient = p.vibrant.opacity(0.6) }
                }
            }
        }
    }

    private var playingHere: Bool {
        guard let c = MusicPlayer.shared.current?.item else { return false }
        return c.parentID == ref.item.id || children.contains { $0.id == c.id }
    }

    private func meta(_ i: MSItem) -> String {
        var parts: [String] = []
        if let y = i.year { parts.append(String(y)) }
        if isArtist { parts.append("\(children.count) album\(children.count == 1 ? "" : "s")") }
        else {
            let n = children.filter { $0.kind == .track }.count
            if n > 0 { parts.append("\(n) song\(n == 1 ? "" : "s")") }
            let total = children.compactMap(\.duration).reduce(0, +)
            if total > 0 { parts.append(Duration.seconds(total).formatted(.units(allowed: [.hours, .minutes], width: .wide))) }
        }
        if let g = i.genres.first { parts.append(g) }
        return parts.joined(separator: " · ")
    }

    private func play(shuffled: Bool) {
        guard let store else { return }
        if isArtist { MusicLibraries.play(ref.item, in: store, shuffled: shuffled) }
        else { MusicPlayer.shared.play(children, from: store, shuffled: shuffled) }
    }

    private func openArtist(of album: MSItem) {
        guard let id = album.parentID else { return }
        var artist = album
        artist.id = id; artist.kind = .artist; artist.title = album.parentTitle ?? ""; artist.thumb = album.grandparentThumb; artist.parentTitle = nil; artist.year = nil; artist.summary = nil
        cinema.path.append(MusicRef(item: artist, serverID: ref.serverID))
    }
}

/// Numbered songs; the playing one shows live bars. Double-click (or the hover play button) plays from there.
struct TrackList: View {
    let tracks: [MSItem]
    let store: MediaServerStore
    var showArt = false
    @State private var hovered: String?

    var body: some View {
        let songs = tracks.filter { $0.kind == .track }
        let discs = Set(songs.compactMap(\.parentIndex)).count > 1
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { n, t in
                if discs, t.index == 1 || n == 0 {
                    Text("Disc \(t.parentIndex ?? 1)").font(Cinema.eyebrow).foregroundStyle(Cinema.faint).padding(.top, n == 0 ? 0 : 18).padding(.bottom, 6)
                }
                row(t, n, songs)
            }
        }
    }

    private func row(_ t: MSItem, _ n: Int, _ songs: [MSItem]) -> some View {
        let player = MusicPlayer.shared
        let isCurrent = player.current?.item.id == t.id
        let isHover = hovered == t.id
        return HStack(spacing: 16) {
            ZStack {
                if isCurrent { EqualizerBars(active: player.isPlaying).frame(width: 16, height: 14) }
                else if isHover { Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(Cinema.paper) }
                else { Text("\(t.index ?? n + 1)").font(.system(size: 14).monospacedDigit()).foregroundStyle(Cinema.faint) }
            }
            .frame(width: 28)
            if showArt {
                RemoteImage([player.coverURL(t, store: store, width: 120)], pixelWidth: 120) { Color.white.opacity(0.06) }
                    .frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 4))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.system(size: 15, weight: isCurrent ? .bold : .medium)).foregroundStyle(isCurrent ? Cinema.ember : Cinema.paper).lineLimit(1)
                if showArt {
                    Text(t.grandparentTitle ?? "").font(.system(size: 12)).foregroundStyle(Cinema.faint).lineLimit(1)
                }
            }
            Spacer()
            if t.viewCount > 0 {
                Text("\(t.viewCount) play\(t.viewCount == 1 ? "" : "s")").font(.system(size: 12)).foregroundStyle(Cinema.faint)
            }
            Text(Fmt.clock(t.duration ?? 0)).font(.system(size: 13).monospacedDigit()).foregroundStyle(Cinema.mist).frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(isHover ? .white.opacity(0.07) : isCurrent ? Cinema.ember.opacity(0.08) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovered = h ? t.id : (hovered == t.id ? nil : hovered) } }
        .onTapGesture(count: 2) { player.play(songs, startAt: n, from: store) }
        .onTapGesture { if isHover { player.play(songs, startAt: n, from: store) } }
        .contextMenu {
            Button("Play", systemImage: "play") { player.play(songs, startAt: n, from: store) }
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([t], from: store) }
            Button("Add to Queue", systemImage: "text.append") { player.addToQueue([t], from: store) }
            Divider()
            Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { MusicLibraries.startRadio(from: t, in: store) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(t.title), \(Fmt.clock(t.duration ?? 0))\(isCurrent ? ", playing" : "")")
        .accessibilityAction { player.play(songs, startAt: n, from: store) }
    }
}

// MARK: - Pieces

/// A spinning vinyl record with the cover as its label. The light on it stays put while the disc turns.
struct Vinyl: View {
    let cover: URL?
    let spinning: Bool
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: !spinning || reduceMotion)) { ctx in
            let angle = (ctx.date.timeIntervalSinceReferenceDate * 200).truncatingRemainder(dividingBy: 360)
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(white: 0.12), Color(white: 0.03)], center: .center, startRadius: 0, endRadius: size / 2))
                ZStack {
                    ForEach(0..<9) { i in
                        Circle().strokeBorder(.white.opacity(i % 3 == 0 ? 0.07 : 0.035), lineWidth: 1)
                            .frame(width: size * (0.42 + CGFloat(i) * 0.062), height: size * (0.42 + CGFloat(i) * 0.062))
                    }
                    RemoteImage([cover], pixelWidth: 300) { Cinema.ember }
                        .frame(width: size * 0.36, height: size * 0.36).clipShape(.circle)
                    Circle().fill(Cinema.ink).frame(width: size * 0.035, height: size * 0.035)
                }
                .rotationEffect(.degrees(angle))
                // Fixed reflections.
                Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.12), .clear, .clear, .white.opacity(0.08), .clear], center: .center))
                    .blendMode(.screen)
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
        }
        .accessibilityHidden(true)
    }
}

/// Four bars dancing while music plays.
struct EqualizerBars: View {
    let active: Bool
    var color: Color = Cinema.ember
    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4) { i in
                    let h = active ? 0.3 + 0.7 * abs(sin(t * (3.1 + Double(i) * 1.7) + Double(i))) : 0.3
                    Capsule().fill(color).frame(maxHeight: .infinity).scaleEffect(y: h, anchor: .bottom)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Mini player and Now Playing

/// A floating bar at the bottom of Library mode while music plays.
struct MiniPlayer: View {
    @Environment(AppModel.self) private var app
    @State private var hover = false
    var body: some View {
        let p = MusicPlayer.shared
        if let t = p.current {
            let cover = p.coverURL(t.item, width: 200)
            HStack(spacing: 14) {
                ZStack {
                    Vinyl(cover: cover, spinning: p.isPlaying, size: 46).offset(x: 14)
                    RemoteImage([cover], pixelWidth: 200) { Color.white.opacity(0.08) }
                        .frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 5))
                }
                .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.item.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1)
                    Text(p.error ?? [t.item.grandparentTitle, t.item.parentTitle].compactMap { $0 }.joined(separator: " — "))
                        .font(.system(size: 12)).foregroundStyle(p.error == nil ? Cinema.mist : .orange).lineLimit(1)
                }
                .frame(minWidth: 160, maxWidth: 280, alignment: .leading)
                HStack(spacing: 6) {
                    Button { p.previous() } label: { Image(systemName: "backward.fill") }.accessibilityLabel("Previous")
                    Button { p.toggle() } label: {
                        Image(systemName: p.isLoading ? "ellipsis" : p.isPlaying ? "pause.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel(p.isPlaying ? "Pause" : "Play")
                    Button { p.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("Next")
                }
                .buttonStyle(CinemaIconButton(size: 36))
                Button { withAnimation(Cinema.glide) { p.expanded = true } } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(CinemaIconButton(size: 30)).help("Now Playing").accessibilityLabel("Open Now Playing")
            }
            .padding(.leading, 10).padding(.trailing, 14).padding(.vertical, 9)
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(LinearGradient(colors: [p.tint.0.opacity(0.55), Cinema.ink.opacity(0.75)], startPoint: .leading, endPoint: .trailing))
                }
            }
            .overlay(alignment: .bottom) {
                GeometryReader { g in
                    Capsule().fill(Cinema.ember).frame(width: max(0, g.size.width * p.progress), height: 2)
                }
                .frame(height: 2).padding(.horizontal, 26).offset(y: -1)
            }
            .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
            .clipShape(.capsule)
            .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
            .scaleEffect(hover ? 1.02 : 1)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: hover)
            .onHover { hover = $0 }
            .onTapGesture(count: 2) { withAnimation(Cinema.glide) { p.expanded = true } }
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The full-window player: the record turning in the cover's light, the controls, and what's coming up.
struct NowPlayingView: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var scrub: Double?
    /// What the right side shows: the lyrics (default), the queue, or nothing.
    @AppStorage("music.nowPlayingPanel") private var panel = "lyrics"
    @FocusState private var focused: Bool

    var body: some View {
        let p = MusicPlayer.shared
        if let t = p.current {
            let cover = p.coverURL(t.item, width: 900)
            GeometryReader { geo in
            let art = min(400, max(220, geo.size.height * 0.42))
            ZStack {
                Cinema.ink.ignoresSafeArea()
                // The cover, huge and blurred, slowly drifting.
                RemoteImage([cover], pixelWidth: 300) { Cinema.ink }
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .blur(radius: 90).saturation(1.5).opacity(0.8)
                    .modifier(KenBurns(active: true))
                LinearGradient(colors: [p.tint.0.opacity(0.4), Cinema.ink.opacity(0.85)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                HStack(spacing: 60) {
                    VStack(spacing: geo.size.height > 760 ? 30 : 18) {
                        ZStack {
                            Vinyl(cover: cover, spinning: p.isPlaying, size: art * 0.95)
                                .offset(x: p.isPlaying ? art * 0.42 : art * 0.15)
                                .animation(.spring(response: 1.1, dampingFraction: 0.8), value: p.isPlaying)
                            RemoteImage([cover], pixelWidth: 900) { GeneratedArtwork(title: t.item.parentTitle ?? t.item.title, symbol: "music.note") }
                                .frame(width: art, height: art).clipShape(.rect(cornerRadius: 8))
                                .shadow(color: .black.opacity(0.6), radius: 50, y: 28)
                                .scaleEffect(p.isPlaying ? 1 : 0.94)
                                .animation(.spring(response: 0.6, dampingFraction: 0.7), value: p.isPlaying)
                                .id(t.id).transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
                        }
                        .frame(width: art * 1.5, height: art)
                        .offset(x: -art * 0.1)
                        VStack(spacing: 6) {
                            Text(t.item.title).font(Cinema.display(34)).foregroundStyle(Cinema.paper).lineLimit(1)
                            Button([t.item.grandparentTitle, t.item.parentTitle].compactMap { $0 }.joined(separator: " — ")) { openAlbum(t) }
                                .buttonStyle(.plain).font(.system(size: 17, weight: .medium)).foregroundStyle(Cinema.mist).lineLimit(1)
                            if let e = p.error { Text(e).font(.caption).foregroundStyle(.orange) }
                        }
                        .frame(maxWidth: 560)
                        scrubber(p).frame(width: 520)
                        HStack(spacing: 26) {
                            Button { p.toggleShuffle() } label: { Image(systemName: "shuffle") }
                                .foregroundStyle(p.shuffle ? Cinema.ember : Cinema.mist).accessibilityLabel(p.shuffle ? "Shuffle on" : "Shuffle off")
                            Button { p.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 26)) }.accessibilityLabel("Previous")
                            Button { p.toggle() } label: {
                                Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 30))
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(width: 76, height: 76).background(Cinema.paper, in: .circle).foregroundStyle(Cinema.ink)
                            }
                            .accessibilityLabel(p.isPlaying ? "Pause" : "Play")
                            Button { p.next() } label: { Image(systemName: "forward.fill").font(.system(size: 26)) }.accessibilityLabel("Next")
                            Button { p.cycleRepeat() } label: { Image(systemName: p.repeatMode.symbol) }
                                .foregroundStyle(p.repeatMode == .off ? Cinema.mist : Cinema.ember).accessibilityLabel("Repeat \(p.repeatMode.rawValue)")
                        }
                        .buttonStyle(.plain).font(.system(size: 19, weight: .semibold)).foregroundStyle(Cinema.paper)
                        HStack(spacing: 10) {
                            Image(systemName: "speaker.fill").foregroundStyle(Cinema.faint)
                            Slider(value: Binding(get: { Double(p.volume) }, set: { p.volume = Float($0) }), in: 0...1).frame(width: 200).tint(Cinema.paper)
                            Image(systemName: "speaker.wave.3.fill").foregroundStyle(Cinema.faint)
                        }
                        .font(.system(size: 12))
                    }
                    if panel == "queue" { QueuePanel().frame(width: 340).frame(maxHeight: art + 120).transition(.move(edge: .trailing).combined(with: .opacity)) }
                    if panel == "lyrics" {
                        LyricsView(style: .cinema).frame(minWidth: 360, maxWidth: 620).frame(maxHeight: geo.size.height - 120)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 60).padding(.top, 70).padding(.bottom, 30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack {
                    HStack {
                        Button { withAnimation(Cinema.glide) { p.expanded = false } } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(CinemaIconButton(size: 38)).keyboardShortcut(.cancelAction).accessibilityLabel("Close Now Playing")
                        Spacer()
                        Button { withAnimation(Cinema.glide) { panel = panel == "lyrics" ? "none" : "lyrics" } } label: { Image(systemName: panel == "lyrics" ? "quote.bubble.fill" : "quote.bubble") }
                            .buttonStyle(CinemaIconButton(size: 38)).help("Lyrics (L)").keyboardShortcut("l", modifiers: [])
                            .accessibilityLabel(panel == "lyrics" ? "Hide lyrics" : "Show lyrics")
                        Button { withAnimation(Cinema.glide) { panel = panel == "queue" ? "none" : "queue" } } label: { Image(systemName: "list.bullet") }
                            .buttonStyle(CinemaIconButton(size: 38)).help("Up Next").accessibilityLabel(panel == "queue" ? "Hide Up Next" : "Show Up Next")
                    }
                    Spacer()
                }
                .padding(.top, 56).padding(.horizontal, 28)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            }
            .animation(.spring(response: 0.6, dampingFraction: 0.85), value: t.id)
            .focusable().focused($focused).focusEffectDisabled()
            .onAppear { focused = true }
            .onKeyPress(.space) { p.toggle(); return .handled }
            .onKeyPress(.rightArrow) { p.seek(to: p.position + 10); return .handled }
            .onKeyPress(.leftArrow) { p.seek(to: p.position - 10); return .handled }
        }
    }

    private func scrubber(_ p: MusicPlayer) -> some View {
        let value = scrub ?? p.progress
        return VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(Cinema.paper).frame(width: g.size.width * value)
                    Circle().fill(Cinema.paper).frame(width: scrub == nil ? 0 : 14, height: scrub == nil ? 0 : 14)
                        .offset(x: g.size.width * value - 7)
                }
                .frame(height: scrub == nil ? 5 : 8)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in withAnimation(.easeOut(duration: 0.1)) { scrub = min(1, max(0, v.location.x / g.size.width)) } }
                    .onEnded { _ in if let s = scrub { p.seek(to: s * p.duration) }; withAnimation { scrub = nil } })
            }
            .frame(height: 18)
            HStack {
                Text(Fmt.clock(value * p.duration))
                Spacer()
                Text("-" + Fmt.clock(max(0, p.duration - value * p.duration)))
            }
            .font(.system(size: 12).monospacedDigit()).foregroundStyle(Cinema.faint)
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Fmt.clock(p.position)) of \(Fmt.clock(p.duration))")
        .accessibilityAdjustableAction { d in p.seek(to: p.position + (d == .increment ? 10 : -10)) }
    }

    private func openAlbum(_ t: MusicPlayer.Track) {
        guard let id = t.item.parentID else { return }
        var album = t.item
        album.id = id; album.kind = .album; album.title = t.item.parentTitle ?? ""; album.parentTitle = t.item.grandparentTitle
        album.parentID = t.item.grandparentID
        withAnimation(Cinema.glide) { MusicPlayer.shared.expanded = false }
        cinema.path.append(MusicRef(item: album, serverID: t.serverID))
    }
}

/// What plays next: drag to reorder, click to jump, swipe or ⌫ to remove.
private struct QueuePanel: View {
    var body: some View {
        let p = MusicPlayer.shared
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Up Next").font(Cinema.headline(22)).foregroundStyle(Cinema.paper)
                Spacer()
                Text("\(p.upNext.count)").font(.system(size: 13).monospacedDigit()).foregroundStyle(Cinema.faint)
            }
            Toggle(isOn: Binding(get: { p.autoplay }, set: { p.autoplay = $0 })) {
                Label("Autoplay similar songs", systemImage: "infinity").font(.system(size: 12, weight: .medium)).foregroundStyle(Cinema.mist)
            }
            .toggleStyle(.switch).controlSize(.mini).tint(Cinema.ember)
            if p.upNext.isEmpty {
                Text(p.repeatMode == .all ? "The queue starts over after this song." : p.autoplay ? "Similar songs will follow." : "Nothing after this song.")
                    .font(.system(size: 13)).foregroundStyle(Cinema.faint)
                Spacer()
            } else {
                List {
                    ForEach(Array(p.upNext)) { t in
                        HStack(spacing: 10) {
                            RemoteImage([p.coverURL(t.item, store: p.store(for: t), width: 120)], pixelWidth: 120) { Color.white.opacity(0.06) }
                                .frame(width: 38, height: 38).clipShape(.rect(cornerRadius: 4))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1)
                                Text(t.item.grandparentTitle ?? "").font(.system(size: 11)).foregroundStyle(Cinema.faint).lineLimit(1)
                            }
                            Spacer()
                            Text(Fmt.clock(t.item.duration ?? 0)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Cinema.faint)
                        }
                        .contentShape(.rect)
                        .onTapGesture(count: 2) { p.jump(to: t) }
                        .contextMenu {
                            Button("Play Now") { p.jump(to: t) }
                            Button("Remove from Queue", role: .destructive) { withAnimation { p.remove(t) } }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .onMove { from, to in
                        let offset = p.index + 1
                        p.move(from: IndexSet(from.map { $0 + offset }), to: to + offset)
                    }
                    .onDelete { set in
                        let items = Array(p.upNext)
                        withAnimation { for i in set { p.remove(items[i]) } }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .padding(20)
        .frame(maxHeight: 560)
        .background(.black.opacity(0.28), in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.1)))
    }
}


// MARK: - Search and suggestions

/// A large pill search field for the music page.
struct MusicSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Cinema.mist)
            TextField("", text: $text, prompt: Text("Songs, albums, artists").foregroundStyle(Cinema.faint))
                .textFieldStyle(.plain).font(.system(size: 16, weight: .medium)).foregroundStyle(Cinema.paper)
                .focused($focused)
                .onKeyPress(.escape) { text = ""; focused = false; return .handled }
            if !text.isEmpty {
                Button { withAnimation(Cinema.glide) { text = "" } } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Cinema.mist).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: 520)
        .background(.white.opacity(focused ? 0.14 : 0.08), in: .capsule)
        .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.3 : 0.1)))
        .animation(.easeOut(duration: 0.2), value: focused)
        .accessibilityLabel("Search music")
    }
}

/// Search results: the best match big, then songs, albums and artists.
struct MusicSearchResults: View {
    let query: String
    let store: MediaServerStore
    @Environment(CinemaState.self) private var cinema
    @State private var results: [MSItem] = []
    @State private var searching = true

    var body: some View {
        let songs = results.filter { $0.kind == .track }
        let albums = results.filter { $0.kind == .album }
        let artists = results.filter { $0.kind == .artist }
        VStack(alignment: .leading, spacing: 40) {
            if results.isEmpty {
                Text(searching ? "Searching…" : "Nothing matches “\(query)”.")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(Cinema.mist).padding(.horizontal, 64).padding(.top, 30)
            } else {
                HStack(alignment: .top, spacing: 40) {
                    if let top = artists.first(where: { $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame }) ?? albums.first ?? artists.first ?? songs.first {
                        topResult(top).frame(width: 360)
                    }
                    if !songs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Songs").font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                            TrackList(tracks: Array(songs.prefix(6)), store: store, showArt: true)
                        }
                    }
                }
                .padding(.horizontal, 64)
                if !albums.isEmpty { MusicShelf(title: "Albums", items: albums, store: store) }
                if !artists.isEmpty {
                    Shelf(title: "Artists") {
                        ForEach(artists) { a in
                            ArtistBubble(artist: a, store: store) { cinema.path.append(MusicRef(item: a, serverID: store.config.id)) }
                        }
                    }
                }
            }
        }
        .task(id: query) {
            searching = true
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            var found = ((try? await store.provider.search(query, limit: 40)) ?? []).filter { [.track, .album, .artist].contains($0.kind) }
            // Servers match names only: when an artist matches, bring their albums and songs too.
            if let artist = found.first(where: { $0.kind == .artist }) {
                let albums = ((try? await store.provider.children(of: artist.id)) ?? []).filter { $0.kind == .album }
                var songs: [MSItem] = []
                for a in albums.prefix(3) where songs.count < 8 { songs += ((try? await store.provider.children(of: a.id)) ?? []).filter { $0.kind == .track } }
                let known = Set(found.map(\.id))
                found += (albums + songs).filter { !known.contains($0.id) }
            }
            guard !Task.isCancelled else { return }
            withAnimation(Cinema.reveal) {
                results = found
                searching = false
            }
        }
    }

    private func topResult(_ i: MSItem) -> some View {
        Button { if i.kind == .track { MusicPlayer.shared.play([i], from: store) } else { cinema.path.append(MusicRef(item: i, serverID: store.config.id)) } } label: {
            VStack(alignment: .leading, spacing: 14) {
                RemoteImage([MusicPlayer.shared.coverURL(i, store: store, width: 400)], pixelWidth: 400) {
                    GeneratedArtwork(title: i.title, symbol: i.kind == .artist ? "music.mic" : "music.note")
                }
                .frame(width: 140, height: 140)
                .clipShape(i.kind == .artist ? AnyShape(Circle()) : AnyShape(.rect(cornerRadius: 8)))
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
                Text(i.title).font(Cinema.display(30)).foregroundStyle(Cinema.paper).lineLimit(2)
                Text([i.kind == .artist ? "Artist" : i.kind == .album ? "Album" : "Song", i.kind == .artist ? nil : (i.grandparentTitle ?? i.parentTitle)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Cinema.mist)
                HStack(spacing: 10) {
                    Button { MusicLibraries.play(i, in: store) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(CinemaPrimaryButton())
                    Button { MusicLibraries.startRadio(from: i, in: store) } label: { Label("Radio", systemImage: "dot.radiowaves.left.and.right") }
                        .buttonStyle(CinemaSecondaryButton())
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.06), in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Genre mixes: one card per genre, playing random songs of it.
struct MixShelf: View {
    let genres: [String]
    let store: MediaServerStore
    let library: MSLibrary
    var body: some View {
        Shelf(title: "Mixes for You", subtitle: "Shuffled from your collection") {
            ForEach(genres, id: \.self) { g in MixCard(genre: g, store: store, library: library) }
        }
    }
}

private struct MixCard: View {
    let genre: String
    let store: MediaServerStore
    let library: MSLibrary
    @State private var hover = false
    @State private var loading = false

    private var hue: Double {
        var h: UInt64 = 1469598103934665603
        for b in genre.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Double(h % 360) / 360
    }

    var body: some View {
        Button {
            loading = true
            Task {
                let songs = await MusicLibraries.mix(genre, in: store, library: library)
                loading = false
                if !songs.isEmpty { MusicPlayer.shared.play(songs, from: store) }
            }
        } label: {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color(hue: hue, saturation: 0.65, brightness: 0.75), Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.3)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "waveform").font(.system(size: 90, weight: .bold)).foregroundStyle(.white.opacity(0.12))
                    .rotationEffect(.degrees(hover ? -8 : 0)).offset(x: 90, y: -50)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MIX").font(Cinema.eyebrow).foregroundStyle(.white.opacity(0.75))
                    Text(genre == genre.lowercased() ? genre.capitalized : genre).font(Cinema.headline(24)).foregroundStyle(.white).lineLimit(2)
                }
                .padding(16)
                if loading || hover {
                    Image(systemName: loading ? "ellipsis" : "play.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(Cinema.ink)
                        .frame(width: 40, height: 40).background(Cinema.paper, in: .circle)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 220, height: 220)
            .clipShape(.rect(cornerRadius: 14))
            .shadow(color: .black.opacity(hover ? 0.55 : 0.3), radius: hover ? 22 : 10, y: hover ? 12 : 5)
            .scaleEffect(hover ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.spring(response: 0.4, dampingFraction: 0.72)) { hover = h } }
        .accessibilityLabel("\(genre.capitalized) mix")
        .accessibilityHint("Plays random songs of this genre")
    }
}
