import SwiftUI
import PilothouseKit
import PilothouseUI

struct CinemaHome: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var because: (CinemaItem, [CinemaItem])?
    @State private var upcoming: [UpcomingTitle] = []

    var body: some View {
        let library = CinemaCatalog.library(app)
        let spotlight = CinemaCatalog.spotlight(app)
        GeometryReader { geo in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 46) {
                    if spotlight.isEmpty {
                        EmptyCinema().frame(height: geo.size.height * 0.8)
                    } else {
                        Spotlight(items: spotlight, height: max(520, geo.size.height * 0.84))
                    }
                    VStack(alignment: .leading, spacing: 48) {
                        ForEach(app.allMediaServers.flatMap { s in s.hubs.filter { $0.style == .continueWatching }.map { (s, $0) } }, id: \.1.id) { pair in
                            ContinueShelf(server: pair.0, hub: pair.1)
                        }
                        if library.count > 0 {
                            Shelf(title: "Just Added", subtitle: "Fresh in your library") {
                                ForEach(Array(library.prefix(16))) { WideCard(item: $0) }
                            }
                        }
                        LeavingSoonShelf()
                        if let (seed, recs) = because, !recs.isEmpty {
                            Shelf(title: "Because you added \(seed.title)") {
                                ForEach(recs.prefix(18)) { CinemaPoster(item: $0) }
                            }
                        }
                        let top = Array(CinemaCatalog.acclaimed(library).prefix(10))
                        if top.count >= 5 {
                            Shelf(title: "Top 10 in Your Library", subtitle: "The highest rated things you own") {
                                ForEach(Array(top.enumerated()), id: \.element.id) { i, item in RankedCard(rank: i + 1, item: item) }
                            }
                        }
                        if !upcoming.isEmpty {
                            Shelf(title: "Coming Soon", subtitle: "On its way to your library") {
                                ForEach(upcoming) { UpcomingCard(entry: $0) }
                            }
                        }
                        ForEach(CinemaCatalog.genreShelves(library), id: \.0) { genre, items in
                            Shelf(title: genre) { ForEach(items.prefix(20)) { CinemaPoster(item: $0) } }
                        }
                    }
                    .padding(.bottom, 80)
                }
            }
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 40 } action: { _, v in cinema.scrolled = v }
        }
        .task { await loadBecause() }
        .task { upcoming = await UpcomingTitle.load(app) }
    }

    private func loadBecause() async {
        guard let seed = CinemaCatalog.library(app).first(where: { $0.tmdbID != nil }), let seerr = app.seerr, let tmdb = seed.tmdbID else { return }
        let recs = (try? await seerr.client.recommendations(tmdbId: tmdb, isMovie: seed.kind == .movie).results) ?? []
        let items = recs.map { CinemaCatalog.item(for: $0, in: app) }
        withAnimation(Cinema.reveal) { because = (seed, items.filter(\.available) + items.filter { !$0.available }) }
    }
}

// MARK: - Spotlight

/// Full-bleed rotating spotlight. Backdrops drift slowly; after a moment the trailer fades in, muted.
struct Spotlight: View {
    let items: [CinemaItem]
    let height: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @AppStorage("cinema.autoplayTrailers") private var autoplay = true
    @AppStorage("cinema.trailerSound") private var sound = false
    @AppStorage("cinema.openingNightSeen") private var introDone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    @State private var trailerOn = false
    @State private var trailerPlaying = false
    @State private var dwell: Double = 0
    @State private var hovering = false
    @State private var palette: [String: Color] = [:]
    @State private var depth: [String: Bool] = [:]
    @State private var pointer: CGPoint = .zero      // -0.5…0.5, follows the cursor for parallax
    @State private var width: CGFloat = 1200

    private var item: CinemaItem { items[index % items.count] }
    private let tick: Double = 0.05
    private var dwellLength: Double { trailerPlaying ? 40 : 11 }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Artwork layers crossfade by id: backdrop, giant title, lifted subject (depth effect).
            ZStack {
                ForEach(items.indices, id: \.self) { i in
                    if i == index % items.count {
                        DepthArtwork(item: items[i], height: height, pointer: pointer, depth: !trailerPlaying,
                                     onPalette: { c in
                                         palette[items[i].id] = c
                                         if i == index % items.count { cinema.ambient = c }
                                     },
                                     onSubject: { found in withAnimation(Cinema.reveal) { depth[items[i].id] = found } })
                        .id(items[i].id)
                        .transition(.opacity.animation(Cinema.crossfade))
                    }
                }
                if trailerOn, let key = item.trailerKey {
                    TrailerView(key: key, style: .ambient, muted: !sound) { s in
                        if s == "playing" { withAnimation(.easeInOut(duration: 1.4)) { trailerPlaying = true } }
                        if s == "ended" || s == "error" { advance() }
                    }
                    .opacity(trailerPlaying ? 1 : 0)
                    .allowsHitTesting(false)
                    .id(key)
                }
            }
            .frame(height: height)
            .clipped()
            .overlay(BackdropFade())

            // Story.
            VStack(alignment: .leading, spacing: 16) {
                Text(item.kind == .movie ? "NEW MOVIE" : "NEW IN SHOWS")
                    .font(Cinema.eyebrow).tracking(3).foregroundStyle(Cinema.ember)
                if depth[item.id] != true || trailerPlaying {
                    TitleArt(item: item, size: 64, maxWidth: 520).transition(.opacity)
                }
                Text(item.metaLine).font(Cinema.meta).foregroundStyle(Cinema.mist)
                if let o = item.overview {
                    Text(o).font(.system(size: 16)).foregroundStyle(Cinema.paper.opacity(0.86))
                        .lineLimit(3).frame(maxWidth: 540, alignment: .leading)
                        .opacity(trailerPlaying ? 0 : 1)
                        .animation(.easeInOut(duration: 1.2), value: trailerPlaying)
                }
                HStack(spacing: 12) {
                    PlayButton(item: item)
                    Button { cinema.open(item) } label: { Label("More Info", systemImage: "info.circle") }
                        .buttonStyle(CinemaSecondaryButton())
                }
                .padding(.top, 6)
            }
            .id(item.id)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 24)), removal: .opacity))
            .padding(.leading, 64)
            .padding(.bottom, height * 0.16)

            // Controls: sound + progress dots.
            HStack(spacing: 14) {
                Spacer()
                if trailerPlaying {
                    Button { sound.toggle() } label: { Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill") }
                        .buttonStyle(CinemaIconButton(size: 36))
                        .help(sound ? "Mute trailer" : "Play trailer sound")
                        .transition(.scale.combined(with: .opacity))
                }
                HStack(spacing: 6) {
                    ForEach(items.indices, id: \.self) { i in
                        Button { Sound.play(.tick); jump(to: i) } label: {
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.25))
                                if i == index % items.count {
                                    Capsule().fill(Cinema.paper).frame(width: 34 * min(1, dwell / dwellLength))
                                }
                            }
                            .frame(width: i == index % items.count ? 34 : 10, height: 4)
                            .animation(Cinema.glide, value: index)
                        }
                        .buttonStyle(.plain)
                        .help(items[i].title)
                        .accessibilityLabel("Show \(items[i].title)")
                        .accessibilityAddTraits(i == index % items.count ? .isSelected : [])
                    }
                }
            }
            .padding(.trailing, 40)
            .padding(.bottom, height * 0.16)
        }
        .frame(height: height)
        .onHover { hovering = $0 }
        // Swipe the spotlight with a drag; arrow keys work too.
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in
            if v.translation.width < -60 { step(1) } else if v.translation.width > 60 { step(-1) }
        })
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.space) {
            if let k = item.trailerKey { cinema.theater = (k, item.title); return .handled }
            return .ignored
        }
        .onContinuousHover { phase in
            withAnimation(.spring(response: 0.9, dampingFraction: 0.85)) {
                switch phase {
                case .active(let p): pointer = CGPoint(x: p.x / max(1, width) - 0.5, y: p.y / height - 0.5)
                case .ended: pointer = .zero
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.environment["PILOTHOUSE_DEMO_POINTER"] != nil { pointer = CGPoint(x: 0.5, y: 0.3) } }
        #endif
        // Restart when the title or its data changes (the first render can come from a cache without trailers).
        .task(id: "\(index)|\(item.id)|\(item.trailerKey ?? "")|\(introDone)") { await run() }
        .onChange(of: cinema.theater == nil) { _, closed in if !closed { trailerOn = false } }
        // Leaving Home (a title page is pushed on top): stop the background trailer entirely.
        .onChange(of: cinema.path.isEmpty) { _, home in
            if !home { trailerOn = false; trailerPlaying = false }
        }
        .onDisappear { trailerOn = false }
    }

    /// Dwell on a title; after 2.5 s start its trailer (if any), then move on.
    private func run() async {
        dwell = 0
        trailerPlaying = false
        trailerOn = false
        if let c = palette[item.id] { cinema.ambient = c }
        var elapsed = 0.0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(tick))
            // Hold while the opening animation, a trailer or another page is in front.
            guard introDone, cinema.theater == nil, cinema.path.isEmpty else { continue }
            elapsed += tick
            // The trailer starts regardless of the pointer; only the auto-advance pauses while you hover.
            if elapsed > 2.5, autoplay, !reduceMotion, item.trailerKey != nil, !trailerOn {
                trailerOn = true
                #if DEBUG
                UserDefaults.standard.set("spotlight trailerOn \(item.title)", forKey: "debug.spotlight")
                #endif
            }

            if !hovering || trailerPlaying { dwell += tick }
            if dwell >= dwellLength { advance(); return }
        }
    }

    private func advance() { jump(to: (index + 1) % items.count) }
    private func step(_ d: Int) {
        Sound.play(.swipe)
        jump(to: (index + d + items.count) % items.count)
    }
    private func jump(to i: Int) {
        withAnimation(Cinema.crossfade) { trailerPlaying = false; trailerOn = false; index = i }
    }
}

/// Backdrop, then the title set huge, then the subject cut out of the backdrop in front of the title —
/// each layer moves at its own speed with the pointer, so the picture has real depth.
struct DepthArtwork: View {
    let item: CinemaItem
    let height: CGFloat
    var pointer: CGPoint
    var depth: Bool
    var onPalette: (Color) -> Void
    var onSubject: (Bool) -> Void
    @State private var hasSubject = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let p = reduceMotion ? .zero : pointer
            ZStack {
                // Background plate: when a subject has been lifted, it's cut out of the backdrop (with a little
                // margin) and the hole is filled by a soft blur of the same image — so the subject exists only once.
                ZStack {
                    if hasSubject && depth {
                        // Content-aware plate: the background continued into the subject's place.
                        PlateImage(item.backdrops, pixelWidth: 1600)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 6)
                            .transition(.opacity)
                    }
                    RemoteImage(item.backdrops, pixelWidth: 1920, onPalette: { onPalette($0.vibrant) }) { Cinema.ink }
                        .frame(width: geo.size.width, height: geo.size.height)
                        .mask {
                            ZStack {
                                Rectangle()
                                if hasSubject && depth {
                                    SubjectImage(item.backdrops, pixelWidth: 1600)
                                        .frame(width: geo.size.width, height: geo.size.height)
                                        .scaleEffect(1.02)
                                        .blur(radius: 3)
                                        .blendMode(.destinationOut)
                                }
                            }
                            .compositingGroup()
                        }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .kenBurns()
                .offset(x: -p.x * 5, y: -p.y * 3)
                .scaleEffect(1.05)
                // The title lives *behind* the subject.
                Text(item.title)
                    .font(.system(size: min(240, geo.size.width / CGFloat(max(4, item.title.count)) * 1.75), weight: .black, design: .serif))
                    .tracking(-2)
                    .foregroundStyle(LinearGradient(colors: [Cinema.paper, Cinema.paper.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    .lineLimit(1).minimumScaleFactor(0.3)
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 10)
                    .frame(width: geo.size.width * 0.92)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, geo.size.height * 0.13)
                    .offset(x: -p.x * 10, y: -p.y * 6)
                    .opacity(hasSubject && depth ? 1 : 0)
                    .scaleEffect(hasSubject && depth ? 1 : 1.06)
                    .blur(radius: hasSubject && depth ? 0 : 12)
                SubjectImage(item.backdrops, pixelWidth: 1600) { found in
                    withAnimation(Cinema.reveal) { hasSubject = found }
                    onSubject(found)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .kenBurns()
                .offset(x: -p.x * 16, y: -p.y * 8)
                .scaleEffect(1.08, anchor: .bottom)              // front subject a touch bigger, standing on the frame
                .shadow(color: .black.opacity(0.55), radius: 26, y: 12)
                .opacity(depth ? 1 : 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: height)
    }
}

/// The title as artwork: transparent logo when there is one, else editorial serif type.
struct TitleArt: View {
    let item: CinemaItem
    var size: CGFloat = 56
    var maxWidth: CGFloat = 520
    @State private var logoFailed = false
    var body: some View {
        if !item.logos.isEmpty && !logoFailed {
            RemoteImage(item.logos, contentMode: .fit, pixelWidth: 800) { serif.opacity(0) }
                .frame(maxWidth: maxWidth * 0.8, maxHeight: size * 2.2, alignment: .leading)
                .shadow(color: .black.opacity(0.5), radius: 20)
        } else { serif }
    }
    private var serif: some View {
        Text(item.title)
            .font(Cinema.display(size))
            .foregroundStyle(Cinema.paper)
            .lineLimit(2).minimumScaleFactor(0.6)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .shadow(color: .black.opacity(0.45), radius: 24, y: 6)
    }
}

/// "Play" / "Resume · 42 min left" when a media server has the title, otherwise the trailer.
struct PlayButton: View {
    let item: CinemaItem
    var large = false
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var working = false

    private var entry: MediaIndex.Entry? { cinema.index.entry(for: item) }
    private var playable: Bool {
        if entry != nil { return true }
        // Before the index has loaded, trust the library; afterwards only what the server really has.
        return cinema.index.loadedAt == nil && app.hasMediaServer && item.available
    }
    private var resume: (label: String, left: String)? {
        guard let i = entry?.item, i.kind == .movie, let r = i.resumePosition, r > 60, let d = i.duration, d > r else { return nil }
        let left = Int((d - r) / 60)
        return ("Resume", left >= 60 ? "\(left / 60) h \(left % 60) min left" : "\(left) min left")
    }

    var body: some View {
        if playable {
            Button(action: play) {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                    Text(working ? "Opening…" : resume?.label ?? (item.kind == .show ? "Play" : "Play"))
                    if let r = resume, !working {
                        Text(r.left).font(.system(size: 13, weight: .medium)).opacity(0.6)
                    }
                }
            }
            .buttonStyle(CinemaPrimaryButton())
            .disabled(working)
        } else if let key = item.trailerKey {
            Button { withAnimation(Cinema.reveal) { cinema.theater = (key, item.title) } } label: {
                Label("Watch Trailer", systemImage: "play.fill")
            }
            .buttonStyle(CinemaPrimaryButton())
        }
    }

    private func play() {
        Sound.play(.play)
        working = true
        Task {
            if let (it, server) = await CinemaPlayback.match(item, app: app, index: cinema.index) {
                if it.kind == .show, let store = app.mediaServer(server), let next = await nextEpisode(of: it, in: store) {
                    app.play(next, server: server)
                } else {
                    app.play(it, server: server)
                }
            } else {
                app.flash("\(item.title) isn't on your media server yet.", .info)
            }
            working = false
        }
    }

    /// For a show: the first episode that isn't fully watched (or S1E1).
    private func nextEpisode(of show: MSItem, in store: MediaServerStore) async -> MSItem? {
        let seasons = ((try? await store.provider.children(of: show.id)) ?? []).filter { ($0.index ?? 0) > 0 }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        var first: MSItem?
        for s in seasons {
            let eps = ((try? await store.provider.children(of: s.id)) ?? []).sorted { ($0.index ?? 0) < ($1.index ?? 0) }
            if first == nil { first = eps.first }
            if let e = eps.first(where: { $0.viewCount == 0 || ($0.resumePosition ?? 0) > 0 }) { return e }
        }
        return first
    }
}

extension CinemaItem {
    /// What VoiceOver says for a card.
    @MainActor func spokenDescription(_ index: MediaIndex) -> String {
        var parts = [title]
        if let y = year { parts.append(String(y)) }
        parts.append(kind == .movie ? "movie" : "show")
        if !available { parts.append("not in your library") }
        else if index.watched(self) { parts.append("watched") }
        else if let p = index.progress(self), p > 0.01 { parts.append("\(Int(p * 100)) percent watched") }
        return parts.joined(separator: ", ")
    }
}

/// Watched check or progress bar, drawn on artwork.
struct WatchBadge: View {
    let item: CinemaItem
    var width: CGFloat
    @Environment(CinemaState.self) private var cinema
    var body: some View {
        ZStack(alignment: .bottom) {
            if let p = cinema.index.progress(item), p > 0.01, p < 0.98 {
                Capsule().fill(.black.opacity(0.55)).frame(height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(Cinema.ember).frame(width: (width - 16) * p) }
                    .padding(.horizontal, 8).padding(.bottom, 8)
            }
            if cinema.index.watched(item) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .heavy)).foregroundStyle(Cinema.ink)
                    .frame(width: 20, height: 20).background(Cinema.paper.opacity(0.92), in: .circle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(8)
                    .help("Watched")
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Shelves & cards

struct Shelf<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content
    @State private var hovering = false
    @State private var position = ScrollPosition(edge: .leading)
    @State private var scrollX: CGFloat = 0
    @State private var overflow: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(LocalizedStringKey(title)).font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                if let subtitle { Text(LocalizedStringKey(subtitle)).font(.system(size: 13)).foregroundStyle(Cinema.faint) }
            }
            .padding(.horizontal, 64)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    content()
                        // Cards bend away near the edges, like a curved screen.
                        .scrollTransition(.interactive, axis: .horizontal) { view, phase in
                            view
                                .rotation3DEffect(.degrees(phase.value * -22), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                                .scaleEffect(1 - abs(phase.value) * 0.08)
                                .opacity(1 - abs(phase.value) * 0.35)
                        }
                }
                    .padding(.horizontal, 64)
                    .padding(.vertical, 40)
                    .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .scrollTargetBehavior(.viewAligned)
            .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentOffset.x, $0.contentSize.width - $0.containerSize.width] } action: { _, v in
                scrollX = v[0]; overflow = v[1]
            }
            .overlay {
                // Arrows only where there is more to see.
                HStack {
                    pager(-1, "chevron.left").opacity(scrollX > 8 ? 1 : 0)
                    Spacer()
                    pager(1, "chevron.right").opacity(scrollX < overflow - 8 ? 1 : 0)
                }
                .opacity(hovering && overflow > 8 ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: hovering)
            }
            .padding(.vertical, -40)
        }
        .scrollReveal()
        .onHover { hovering = $0 }
    }

    private func pager(_ dir: CGFloat, _ symbol: String) -> some View {
        Button {
            withAnimation(Cinema.glide) { position.scrollTo(x: max(0, (position.point?.x ?? 0) + dir * 900)) }
        } label: {
            Image(systemName: symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(Cinema.paper)
                .frame(width: 52).frame(maxHeight: .infinity)
                .background(LinearGradient(colors: [Cinema.ink.opacity(0.8), .clear], startPoint: dir < 0 ? .leading : .trailing, endPoint: dir < 0 ? .trailing : .leading))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Portrait poster that lifts and glows on hover.
struct CinemaPoster: View {
    let item: CinemaItem
    var width: CGFloat = 168
    @Environment(CinemaState.self) private var cinema
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false
    @State private var tilt: CGPoint = .zero         // -0.5…0.5 pointer position over the card
    @State private var lifted = false
    @State private var frame: CGRect = .zero

    var body: some View {
        Button { cinema.open(item, from: frame) } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    ZStack {
                        // While the subject steps out, the poster behind it shows the content-aware fill
                        // in its place — so the character is never there twice.
                        if hover && lifted {
                            PlateImage(item.posters, pixelWidth: 500)
                                .frame(width: width, height: width * 1.5)
                                .blur(radius: 2)
                        }
                        RemoteImage(item.posters, pixelWidth: 500) { PosterFallback(item: item) }
                            .frame(width: width, height: width * 1.5)
                            .mask {
                                ZStack {
                                    Rectangle()
                                    if hover && lifted {
                                        SubjectImage(item.posters, pixelWidth: 500)
                                            .frame(width: width, height: width * 1.5)
                                            .scaleEffect(1.03)
                                            .blur(radius: 2)
                                            .blendMode(.destinationOut)
                                    }
                                }
                                .compositingGroup()
                            }
                    }
                        .frame(width: width, height: width * 1.5)
                        .clipShape(.rect(cornerRadius: 10))
                        .overlay {
                            // Moving sheen, like light catching a print.
                            RadialGradient(colors: [.white.opacity(hover ? 0.22 : 0), .clear], center: UnitPoint(x: 0.5 + tilt.x, y: 0.5 + tilt.y),
                                           startRadius: 0, endRadius: width * 0.9)
                                .blendMode(.plusLighter)
                                .clipShape(.rect(cornerRadius: 10))
                        }
                        .overlay(alignment: .topTrailing) {
                            if !item.available {
                                Text("Not in library").font(.system(size: 10, weight: .bold)).foregroundStyle(Cinema.ink)
                                    .padding(.horizontal, 7).padding(.vertical, 3).background(Cinema.paper.opacity(0.9), in: .capsule).padding(8)
                            }
                        }
                        .overlay(WatchBadge(item: item, width: width))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(hover ? 0.35 : 0.06), lineWidth: 1))
                        .brightness(hover && lifted ? -0.1 : 0)
                    // The subject steps out of the frame: unclipped, larger, raised, in front of the border.
                    if hover && !reduceMotion {
                        SubjectImage(item.posters, pixelWidth: 500) { found in withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { lifted = found } }
                            .frame(width: width, height: width * 1.5)
                            .scaleEffect(lifted ? 1.09 : 1, anchor: .bottom)
                            .offset(x: tilt.x * -6, y: lifted ? -width * 0.035 : 0)
                            .shadow(color: .black.opacity(0.65), radius: 18, y: 14)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("cinema")) } action: { frame = $0 }
                .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(tilt.x) * 18), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(-tilt.y) * 14), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                .shadow(color: .black.opacity(hover ? 0.6 : 0.3), radius: hover ? 26 : 10, x: -tilt.x * 16, y: hover ? 16 : 6)
                .scaleEffect(hover ? 1.06 : 1)
                .zIndex(hover ? 1 : 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1)
                    Text(item.year.map(String.init) ?? " ").font(.system(size: 12)).foregroundStyle(Cinema.faint)
                }
                .frame(width: width, alignment: .leading)
                .opacity(hover ? 1 : 0.75)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.spokenDescription(cinema.index))
        .accessibilityHint("Opens the title page")
        .zIndex(hover ? 10 : 0)
        .onHover { h in
            if h { Sound.play(.tick) }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                hover = h
                if !h { tilt = .zero; lifted = false }
            }
        }
        .onContinuousHover { phase in
            if case .active(let p) = phase {
                withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.8)) {
                    tilt = CGPoint(x: min(0.5, max(-0.5, p.x / width - 0.5)), y: min(0.5, max(-0.5, p.y / (width * 1.5) - 0.5)))
                }
            }
        }
        .contextMenu { CinemaItemMenu(item: item) }
        #if DEBUG
        .task {
            // Screenshot automation: PILOTHOUSE_DEMO_HOVER=<title> shows that poster hovered.
            if ProcessInfo.processInfo.environment["PILOTHOUSE_DEMO_HOVER"] == item.title {
                try? await Task.sleep(for: .seconds(1))
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { hover = true; tilt = CGPoint(x: 0.32, y: -0.22) }
            }
        }
        #endif
    }
}

/// Landscape card for "Just Added": backdrop with the title set on it.
struct WideCard: View {
    let item: CinemaItem
    @Environment(CinemaState.self) private var cinema
    @State private var hover = false
    @State private var frame: CGRect = .zero

    var body: some View {
        Button { cinema.open(item, from: frame, backdrop: !item.backdrops.isEmpty) } label: {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(item.backdrops.isEmpty ? item.posters : item.backdrops, pixelWidth: 900) { PosterFallback(item: item) }
                    .frame(width: 340, height: 191)
                    .scaleEffect(hover ? 1.08 : 1)
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                WatchBadge(item: item, width: 340)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(Cinema.headline(19)).foregroundStyle(Cinema.paper).lineLimit(1)
                    Text(item.metaLine).font(.system(size: 11, weight: .medium)).foregroundStyle(Cinema.mist).lineLimit(1)
                }
                .padding(14)
            }
            .frame(width: 340, height: 191)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("cinema")) } action: { frame = $0 }
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(hover ? 0.35 : 0.06)))
            .shadow(color: .black.opacity(hover ? 0.6 : 0.3), radius: hover ? 26 : 10, y: hover ? 16 : 6)
            .scaleEffect(hover ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.spokenDescription(cinema.index))
        .onHover { h in withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { hover = h } }
        .contextMenu { CinemaItemMenu(item: item) }
    }
}

/// Giant outlined numeral tucked behind the poster.
struct RankedCard: View {
    let rank: Int
    let item: CinemaItem
    var body: some View {
        HStack(alignment: .bottom, spacing: -26) {
            Text("\(rank)")
                .font(.system(size: 150, weight: .black, design: .serif))
                .foregroundStyle(Cinema.ink)
                .shadow(color: Cinema.paper.opacity(0.9), radius: 0.6)
                .shadow(color: Cinema.paper.opacity(0.9), radius: 0.6)
                .overlay(
                    Text("\(rank)").font(.system(size: 150, weight: .black, design: .serif))
                        .foregroundStyle(LinearGradient(colors: [Cinema.paper.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
                )
                .offset(y: 26)
            CinemaPoster(item: item, width: 150)
        }
    }
}

struct PosterFallback: View {
    let item: CinemaItem
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hue: Double(abs(item.title.hashValue % 360)) / 360, saturation: 0.45, brightness: 0.35), Cinema.ink],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(item.title).font(Cinema.headline(18)).foregroundStyle(Cinema.paper.opacity(0.85))
                .multilineTextAlignment(.center).padding(12)
        }
    }
}

struct CinemaItemMenu: View {
    let item: CinemaItem
    @Environment(CinemaState.self) private var cinema
    var body: some View {
        Button("Open") { cinema.open(item) }
        if let key = item.trailerKey { Button("Watch Trailer") { cinema.theater = (key, item.title) } }
        Button(cinema.myList.contains(item.id) ? "Remove from My List" : "Add to My List") { cinema.toggleList(item) }
    }
}

// MARK: - Coming soon

struct UpcomingTitle: Identifiable, Hashable {
    let id: String
    let date: Date
    let title: String
    let note: String
    let backdrop: [URL?]
    let item: CinemaItem?

    @MainActor
    static func load(_ app: AppModel) async -> [UpcomingTitle] {
        let start = Date.now, end = start.addingTimeInterval(45 * 86_400)
        var out: [UpcomingTitle] = []
        let shows = CinemaCatalog.shows(app), movies = CinemaCatalog.movies(app)
        for s in app.allSonarr {
            var seen = Set<Int>()
            for e in (try? await s.client.calendar(start: start, end: end, unmonitored: false)) ?? [] where !(e.hasFile ?? false) {
                guard let d = e.airDateUtc, seen.insert(e.seriesId).inserted else { continue }
                let item = shows.first { $0.source == .sonarr(e.seriesId) }
                out.append(UpcomingTitle(id: "e\(e.id)", date: d, title: e.series?.title ?? item?.title ?? "",
                                         note: "Season \(e.seasonNumber) · Episode \(e.episodeNumber)",
                                         backdrop: item?.backdrops ?? [], item: item))
            }
        }
        for r in app.allRadarr {
            for m in (try? await r.client.calendar(start: start, end: end, unmonitored: false)) ?? [] where !m.downloaded {
                guard let d = [m.digitalRelease, m.physicalRelease].compactMap({ $0 }).filter({ $0 >= start }).min() else { continue }
                let item = movies.first { $0.source == .radarr(m.id ?? -1) }
                out.append(UpcomingTitle(id: "m\(m.id ?? 0)", date: d, title: m.title, note: "New movie",
                                         backdrop: item?.backdrops ?? r.fanartURLs(m), item: item))
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    var when: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInTomorrow(date) { return "Tomorrow" }
        if let days = cal.dateComponents([.day], from: .now, to: date).day, days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.wide).day())
    }
}

struct UpcomingCard: View {
    let entry: UpcomingTitle
    @Environment(CinemaState.self) private var cinema
    @State private var hover = false
    var body: some View {
        Button { if let i = entry.item { cinema.open(i) } } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    RemoteImage(entry.backdrop, pixelWidth: 700) { Cinema.ink.opacity(0.6) }
                        .frame(width: 300, height: 169).clipShape(.rect(cornerRadius: 12))
                        .saturation(hover ? 1 : 0.55)
                    Text(entry.when.uppercased())
                        .font(.system(size: 11, weight: .heavy)).tracking(1.5).foregroundStyle(Cinema.ink)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Cinema.ember, in: .capsule).padding(10)
                }
                .shadow(color: .black.opacity(0.4), radius: hover ? 22 : 8, y: 8)
                .scaleEffect(hover ? 1.04 : 1)
                Text(entry.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1)
                Text(entry.note).font(.system(size: 12)).foregroundStyle(Cinema.faint)
            }
            .frame(width: 300, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(entry.title), \(entry.note), arriving \(entry.when)")
        .onHover { h in withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { hover = h } }
    }
}

// MARK: - Continue watching (media servers)

struct ContinueShelf: View {
    let server: MediaServerStore
    let hub: MSHub
    @Environment(AppModel.self) private var app
    var body: some View {
        Shelf(title: "Continue Watching") {
            ForEach(hub.items) { i in
                Button { app.play(i, server: server.config.id) } label: {
                    ZStack(alignment: .bottomLeading) {
                        RemoteImage(server.backdrop(i), pixelWidth: 700) { Cinema.ink.opacity(0.6) }
                            .frame(width: 320, height: 180)
                        LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(i.grandparentTitle ?? i.title).font(Cinema.headline(17)).foregroundStyle(Cinema.paper).lineLimit(1)
                            if let p = i.progress {
                                Capsule().fill(.white.opacity(0.25)).frame(height: 3)
                                    .overlay(alignment: .leading) { Capsule().fill(Cinema.ember).frame(width: 290 * p, height: 3) }
                            }
                        }
                        .padding(14)
                        Image(systemName: "play.circle.fill").font(.system(size: 44)).foregroundStyle(Cinema.paper.opacity(0.9))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: 320, height: 180).clipShape(.rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct EmptyCinema: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "film.stack").font(.system(size: 54, weight: .light)).foregroundStyle(Cinema.ember)
            Text("Your library is waiting").font(Cinema.display(40)).foregroundStyle(Cinema.paper)
            Text("Connect Radarr, Sonarr or a media server and your movies and shows appear here.")
                .font(.system(size: 16)).foregroundStyle(Cinema.mist)
            Button("Open Settings") { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
                .buttonStyle(CinemaPrimaryButton())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
