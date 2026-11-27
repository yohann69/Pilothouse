import SwiftUI
import PilothouseKit
import PilothouseUI

// MARK: - Finding Lidarr music on the media servers

extension MusicLibraries {
    private static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
            .filter { $0.isLetter || $0.isNumber }
    }

    /// The media-server album matching a Lidarr album (same title and artist), on the first server that has it.
    static func findAlbum(_ title: String, artist: String, app: AppModel) async -> (MediaServerStore, MSItem)? {
        for s in app.allMediaServers where s.libraries.contains(where: { $0.type == .music }) {
            let hits = (try? await s.provider.search(title, limit: 30)) ?? []
            let albums = hits.filter { $0.kind == .album && norm($0.title) == norm(title) }
            if let a = albums.first(where: { norm($0.parentTitle ?? "") == norm(artist) }) ?? (albums.count == 1 ? albums.first : nil) {
                return (s, a)
            }
        }
        return nil
    }

    static func findArtist(_ name: String, app: AppModel) async -> (MediaServerStore, MSItem)? {
        for s in app.allMediaServers where s.libraries.contains(where: { $0.type == .music }) {
            let hits = (try? await s.provider.search(name, limit: 30)) ?? []
            if let a = hits.first(where: { $0.kind == .artist && norm($0.title) == norm(name) }) { return (s, a) }
        }
        return nil
    }
}

extension AppModel {
    var hasMusicLibrary: Bool { allMediaServers.contains { $0.libraries.contains { $0.type == .music } } }

    /// Plays a Lidarr album or artist from whichever media server has it.
    func playFromServer(album: String? = nil, artist: String, shuffled: Bool = false) {
        Task {
            let found = if let album { await MusicLibraries.findAlbum(album, artist: artist, app: self) }
                        else { await MusicLibraries.findArtist(artist, app: self) }
            guard let (store, item) = found else {
                flash("“\(album ?? artist)” isn't on your media server yet", .error)
                return
            }
            let tracks = await MusicLibraries.tracks(of: item, in: store)
            guard !tracks.isEmpty else { flash("No songs found for “\(album ?? artist)”", .error); return }
            MusicPlayer.shared.play(tracks, from: store, shuffled: shuffled)
        }
    }
}

// MARK: - Sidebar mini player

/// Compact glass player at the bottom of the Manage sidebar; the cover opens Now Playing.
struct ManageMiniPlayer: View {
    @State private var showPopover = false
    @State private var hover = false

    var body: some View {
        let p = MusicPlayer.shared
        if let t = p.current {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button { showPopover.toggle() } label: {
                        RemoteImage([p.coverURL(t.item, width: 160)], pixelWidth: 160) {
                            ZStack {
                                LinearGradient(colors: [p.tint.1.opacity(0.7), p.tint.0], startPoint: .topLeading, endPoint: .bottomTrailing)
                                Image(systemName: "music.note").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                            }
                        }
                        .frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 6))
                            .overlay(alignment: .bottomTrailing) {
                                if p.isPlaying { EqualizerBars(active: true, color: .white).frame(width: 10, height: 8).padding(3) }
                            }
                    }
                    .buttonStyle(.plain)
                    .help("Now Playing")
                    .accessibilityLabel("Open Now Playing")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.item.title).font(.callout.weight(.semibold)).lineLimit(1)
                        Text(p.error ?? t.item.grandparentTitle ?? "").font(.caption).foregroundStyle(p.error == nil ? Color.secondary : Color.orange).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    Button { p.stop() } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 28, height: 28) }
                        .help("Stop and clear the queue").accessibilityLabel("Stop").foregroundStyle(.secondary)
                    Spacer()
                    Button { p.previous() } label: { Image(systemName: "backward.fill").frame(width: 32, height: 28) }.accessibilityLabel("Previous")
                    Button { p.toggle() } label: {
                        Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 36, height: 30)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .keyboardShortcut(" ", modifiers: [.option])
                    .accessibilityLabel(p.isPlaying ? "Pause" : "Play")
                    Button { p.next() } label: { Image(systemName: "forward.fill").frame(width: 32, height: 28) }.accessibilityLabel("Next")
                    Spacer()
                    Button { showPopover.toggle() } label: { Image(systemName: "list.bullet").font(.caption.weight(.bold)).frame(width: 28, height: 28) }
                        .help("Up Next").accessibilityLabel("Up Next").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                ProgressView(value: p.progress).progressViewStyle(.linear).controlSize(.mini).tint(.accentColor)
            }
            .padding(10)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
            .padding(.horizontal, 10).padding(.bottom, 4)
            .popover(isPresented: $showPopover, arrowEdge: .trailing) { ManageNowPlaying().frame(width: 380, height: 680) }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Now Playing in Manage mode: cover, scrubber, transport and the queue, in a popover.
struct ManageNowPlaying: View {
    @Environment(AppModel.self) private var app
    @State private var scrub: Double?
    @AppStorage("music.popoverTab") private var tab = "lyrics"

    var body: some View {
        let p = MusicPlayer.shared
        if let t = p.current {
            VStack(spacing: Space.m) {
                RemoteImage([p.coverURL(t.item, width: 600)], pixelWidth: 600) {
                    ZStack {
                        LinearGradient(colors: [p.tint.1.opacity(0.7), p.tint.0], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "music.note").font(.system(size: 60, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    }
                }
                    .frame(width: 200, height: 200).clipShape(.rect(cornerRadius: 12))
                    .shadow(color: p.tint.0.opacity(0.6), radius: 24, y: 10)
                    .scaleEffect(p.isPlaying ? 1 : 0.94)
                    .animation(Motion.bold, value: p.isPlaying)
                VStack(spacing: 2) {
                    Text(t.item.title).font(.headline).lineLimit(1)
                    Text([t.item.grandparentTitle, t.item.parentTitle].compactMap { $0 }.joined(separator: " — ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                VStack(spacing: 2) {
                    Slider(value: Binding(get: { scrub ?? p.progress }, set: { scrub = $0 }), in: 0...1) { editing in
                        if !editing, let s = scrub { p.seek(to: s * p.duration); scrub = nil }
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Position")
                    HStack {
                        Text(Fmt.clock((scrub ?? p.progress) * p.duration))
                        Spacer()
                        Text("-" + Fmt.clock(max(0, p.duration - (scrub ?? p.progress) * p.duration)))
                    }
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                GlassEffectContainer(spacing: Space.xs) {
                    HStack(spacing: Space.s) {
                        Button { p.toggleShuffle() } label: { Image(systemName: "shuffle") }
                            .foregroundStyle(p.shuffle ? Color.accentColor : .secondary).accessibilityLabel(p.shuffle ? "Shuffle on" : "Shuffle off")
                        Button { p.previous() } label: { Image(systemName: "backward.fill") }.accessibilityLabel("Previous")
                        Button { p.toggle() } label: {
                            Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 30)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.glassProminent).controlSize(.large)
                        .accessibilityLabel(p.isPlaying ? "Pause" : "Play")
                        Button { p.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("Next")
                        Button { p.cycleRepeat() } label: { Image(systemName: p.repeatMode.symbol) }
                            .foregroundStyle(p.repeatMode == .off ? .secondary : Color.accentColor).accessibilityLabel("Repeat \(p.repeatMode.rawValue)")
                    }
                    .buttonStyle(.glass)
                }
                HStack {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { Double(p.volume) }, set: { p.volume = Float($0) }), in: 0...1).controlSize(.mini)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
                .font(.caption)
                Divider()
                HStack {
                    Picker("", selection: $tab) { Text("Lyrics").tag("lyrics"); Text("Up Next").tag("queue") }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    if app.hasAnyService {
                        Button("Open in Library") {
                            app.mode = .library
                            Task { try? await Task.sleep(for: .milliseconds(400)); withAnimation(Cinema.glide) { p.expanded = true } }
                        }
                        .buttonStyle(.link).font(.caption)
                    }
                }
                if tab == "queue" {
                    Toggle("Autoplay similar songs", isOn: Binding(get: { p.autoplay }, set: { p.autoplay = $0 })).toggleStyle(.switch).controlSize(.mini).font(.caption)
                }
                if tab == "lyrics" {
                    LyricsView(style: .compact).frame(maxHeight: .infinity)
                } else if p.upNext.isEmpty {
                    Text("Nothing after this song.").font(.caption).foregroundStyle(.secondary).frame(maxHeight: .infinity, alignment: .top)
                } else {
                    List {
                        ForEach(Array(p.upNext)) { q in
                            HStack {
                                Text(q.item.title).lineLimit(1)
                                Spacer()
                                Text(Fmt.clock(q.item.duration ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .contentShape(.rect)
                            .onTapGesture(count: 2) { p.jump(to: q) }
                            .contextMenu {
                                Button("Play Now") { p.jump(to: q) }
                                Button("Remove from Queue", role: .destructive) { p.remove(q) }
                            }
                        }
                        .onMove { from, to in
                            let offset = p.index + 1
                            p.move(from: IndexSet(from.map { $0 + offset }), to: to + offset)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .padding(Space.l)
        } else {
            ContentUnavailableView("Nothing Playing", systemImage: "music.note")
        }
    }
}

// MARK: - Library pieces

/// A play button that appears over an album or artist tile on hover.
struct MusicHoverPlay: ViewModifier {
    let item: MSItem
    let store: MediaServerStore?
    let size: CGFloat
    @State private var hover = false

    func body(content: Content) -> some View {
        if let store, [.album, .artist].contains(item.kind) {
            content
                .overlay(alignment: .topLeading) {
                    ZStack(alignment: .bottomTrailing) {
                        Color.clear.allowsHitTesting(false)
                        if hover {
                            Button { MusicLibraries.play(item, in: store) } label: {
                                Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).frame(width: 38, height: 38)
                            }
                            .buttonStyle(.glassProminent).buttonBorderShape(.circle)
                            .padding(8)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                            .help("Play \(item.title)")
                            .accessibilityLabel("Play \(item.title)")
                        }
                    }
                    .frame(width: size, height: size)
                }
                .onHover { h in withAnimation(Motion.snappy) { hover = h } }
        } else {
            content
        }
    }
}

/// A music library's songs as a table: double-click plays the list from that song.
struct SongsTable: View {
    let songs: [MSItem]
    let store: MediaServerStore
    var loadMore: () -> Void
    @State private var selection = Set<MSItem.ID>()

    var body: some View {
        let player = MusicPlayer.shared
        Table(songs, selection: $selection) {
            TableColumn("") { (t: MSItem) in
                if player.current?.item.id == t.id {
                    EqualizerBars(active: player.isPlaying, color: .accentColor).frame(width: 12, height: 10)
                } else {
                    RemoteImage(store.cover(t, width: 80), pixelWidth: 80) { Color.secondary.opacity(0.15) }
                        .frame(width: 24, height: 24).clipShape(.rect(cornerRadius: 3))
                }
            }
            .width(30)
            TableColumn("Title") { (t: MSItem) in
                Text(t.title).fontWeight(player.current?.item.id == t.id ? .semibold : .regular)
                    .foregroundStyle(player.current?.item.id == t.id ? Color.accentColor : .primary)
                    .onAppear { if t.id == songs.last?.id { loadMore() } }
            }
            TableColumn("Artist") { (t: MSItem) in Text(t.grandparentTitle ?? "").foregroundStyle(.secondary) }
            TableColumn("Album") { (t: MSItem) in Text(t.parentTitle ?? "").foregroundStyle(.secondary) }
            TableColumn("Plays") { (t: MSItem) in Text(t.viewCount > 0 ? "\(t.viewCount)" : "").monospacedDigit().foregroundStyle(.secondary) }
                .width(50)
            TableColumn("Time") { (t: MSItem) in Text(Fmt.clock(t.duration ?? 0)).monospacedDigit().foregroundStyle(.secondary) }
                .width(56)
        }
        .contextMenu(forSelectionType: MSItem.ID.self) { ids in
            let picked = songs.filter { ids.contains($0.id) }
            if !picked.isEmpty {
                Button("Play", systemImage: "play") { play(picked) }
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(picked, from: store) }
                Button("Add to Queue", systemImage: "text.append") { player.addToQueue(picked, from: store) }
                Divider()
                Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { MusicLibraries.startRadio(from: picked[0], in: store) }
            }
        } primaryAction: { ids in
            play(songs.filter { ids.contains($0.id) })
        }
        .onKeyPress(.return) {
            play(songs.filter { selection.contains($0.id) })
            return .handled
        }
    }

    /// One song plays the whole list from there; several play just those.
    private func play(_ picked: [MSItem]) {
        if picked.count == 1, let i = songs.firstIndex(of: picked[0]) { MusicPlayer.shared.play(songs, startAt: i, from: store) }
        else if !picked.isEmpty { MusicPlayer.shared.play(picked, from: store) }
    }
}
