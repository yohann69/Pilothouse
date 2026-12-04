import SwiftUI
import PilothouseKit
import PilothouseUI

/// A title's page: the artwork is the page. Story, people and "more like this" — nothing technical.
struct CinemaTitleView: View {
    let item: CinemaItem
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var details = CinemaDetails()
    @State private var offset: CGFloat = 0
    @State private var appeared = false
    @State private var heroSettled = false
    @State private var cover: (dominant: Color, vibrant: Color)?
    @State private var life: (events: [LifeEvent], downloadIDs: [String], requestIDs: [Int], seerrMediaID: Int?) = ([], [], [], nil)
    @State private var confirmDelete = false
    @State private var episodes: [SonarrEpisode] = []
    @State private var season: Int?
    @State private var requesting = false
    @State private var trailerOn = false
    @State private var trailerPlaying = false
    @AppStorage("cinema.autoplayTrailers") private var autoplay = true
    @AppStorage("cinema.trailerSound") private var sound = false
    // Two balanced columns on wide windows: measured heights decide where the story goes.
    @State private var leftHeight: CGFloat = 0
    @State private var panelHeight: CGFloat = 0
    @State private var storyHeight: CGFloat = 0
    @State private var storyOnRight = true
    @State private var similarHeight: CGFloat = 0
    @State private var seasonForward = true
    @Namespace private var seasonNS

    /// Keeps the two columns even: the story goes right only if the main column is at least as tall as
    /// the info panel plus the story; otherwise it joins the main column.
    private func balance() {
        guard leftHeight > 0, panelHeight > 0 else { return }
        let story = life.events.count >= 2 ? storyHeight + 40 : 0
        let mainWithoutStory = leftHeight - (storyOnRight ? 0 : storyHeight + 52)
        let shouldBeRight = mainWithoutStory >= panelHeight + story - 80
        if shouldBeRight != storyOnRight { withAnimation(Cinema.glide) { storyOnRight = shouldBeRight } }
    }

    /// "More Like This" grows by whole rows to fill the space the side column takes.
    private func similarCount(wide: Bool, width: CGFloat) -> Int {
        guard wide else { return 18 }
        let columns = max(1, Int((width - 300 - 48 - 128 + 22) / (172)))
        // Sized from the rest of the column (not from its own height), so it can't feed back on itself.
        let rest = leftHeight - similarHeight
        let side = panelHeight + (storyOnRight ? storyHeight + 40 : 0)
        let neededRows = Int(((side - rest) / 290).rounded(.up))
        let rows = min(5, max((18 + columns - 1) / columns, neededRows))
        return min(details.similar.count, rows * columns)
    }

    /// The rest of the film series, in order, this one marked.
    private func collectionSection(_ c: (name: String, items: [CinemaItem])) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(c.name).font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                Text("\(c.items.count) films · \(c.items.filter(\.available).count) in your library").font(.system(size: 13)).foregroundStyle(Cinema.faint)
            }
            .padding(.horizontal, 64)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(Array(c.items.enumerated()), id: \.element.id) { n, part in
                        let here = part.tmdbID == item.tmdbID
                        VStack(alignment: .leading, spacing: 8) {
                            CinemaPoster(item: part, width: 140)
                                .overlay(alignment: .topLeading) {
                                    Text("\(n + 1)").font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(here ? Cinema.ink : Cinema.paper)
                                        .frame(width: 26, height: 26).background(here ? Cinema.ember : .black.opacity(0.6), in: .circle)
                                        .padding(8).allowsHitTesting(false)
                                }
                                .opacity(here ? 1 : 0.92)
                            if here {
                                Label("You're here", systemImage: "location.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Cinema.ember)
                            }
                        }
                    }
                }
                .padding(.horizontal, 64).padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var storySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Its Story").font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
            LifeTimeline(events: life.events)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let heroH = max(560, geo.size.height * 0.9)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    hero(height: heroH)
                    let wide = geo.size.width >= 1180
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 52) {
                            if !details.ratings.isEmpty {
                                VStack(alignment: .leading, spacing: 14) {
                                    Text("Ratings").font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                                    HStack(spacing: 28) {
                                        if let c = details.composite { CompositeScore(score: c.score, sources: c.sources, large: true) }
                                        ScrollView(.horizontal) { RatingsStrip(scores: details.ratings) }.scrollIndicators(.hidden)
                                    }
                                }
                                .padding(.horizontal, 64)
                            }
                            if item.kind == .show, !episodes.isEmpty { episodesSection }
                            // The story sits under the info panel when the main column is long enough to match it,
                            // otherwise here, so neither column ends in a big empty gap.
                            if (!wide || !storyOnRight), life.events.count >= 2 { storySection.padding(.horizontal, 64).measured { storyHeight = $0 } }
                            if !details.cast.isEmpty { castSection.scrollReveal() }
                            CinemaAwardsSection(item: item).scrollReveal()
                            if let c = details.collection { collectionSection(c).scrollReveal() }
                            if !details.similar.isEmpty {
                                VStack(alignment: .leading, spacing: 18) {
                                    Text("More Like This").font(Cinema.headline(24)).foregroundStyle(Cinema.paper).padding(.horizontal, 64)
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 22, alignment: .top)], spacing: 30) {
                                        ForEach(details.similar.prefix(similarCount(wide: wide, width: geo.size.width))) { CinemaPoster(item: $0, width: 150) }
                                    }
                                    .padding(.horizontal, 64)
                                }
                                .measured { similarHeight = $0 }
                                .scrollReveal()
                            }
                            if !wide {
                                InfoPanel(item: item, facts: details.facts, details: details).padding(.horizontal, 64)
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .measured { leftHeight = $0; balance() }
                        if wide {
                            VStack(alignment: .leading, spacing: 40) {
                                InfoPanel(item: item, facts: details.facts, details: details).measured { panelHeight = $0; balance() }
                                if storyOnRight, life.events.count >= 2 { storySection.padding(.horizontal, 8).measured { storyHeight = $0 } }
                            }
                            .frame(width: 300)
                            .fixedSize(horizontal: false, vertical: true)   // natural heights: the poster keeps its 2:3 size
                            .padding(.trailing, 48)
                            .offset(y: -60)              // tucks up into the hero's fade, like a page margin note
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                    .padding(.top, 8)
                    .padding(.bottom, 90)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 40)
                }
            }
            .scrollIndicators(.hidden)
            .background {
                // The page takes its colours from the cover art.
                if let cover {
                    LinearGradient(stops: [.init(color: cover.vibrant.opacity(0.30), location: 0.35),
                                           .init(color: cover.dominant.opacity(0.22), location: 0.7),
                                           .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                offset = y
                cinema.scrolled = y > 40
            }
        }
        .ignoresSafeArea()
        .task {
            if cinema.arrivedByFlight == item.id {
                // The artwork flew in already: start in place, only the text eases in.
                cinema.arrivedByFlight = nil
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { heroSettled = true }
                withAnimation(Cinema.reveal.delay(0.1)) { appeared = true }
            } else {
                withAnimation(Cinema.reveal.delay(0.15)) { appeared = true; heroSettled = true }
            }
            await details.load(item, app: app)
            try? await Task.sleep(for: .seconds(3))
            if autoplay, withTrailer.trailerKey != nil, cinema.theater == nil { trailerOn = true }
        }
        .task { await loadEpisodes() }
        .task { life = await TitleLife.events(for: item, app: app, index: cinema.index) }
        .sheet(isPresented: $confirmDelete) {
            DeleteEverywhereSheet(item: item, downloadIDs: life.downloadIDs, requestIDs: life.requestIDs, seerrMediaID: life.seerrMediaID) {
                cinema.back()
                Task { await CinemaLoader.refresh(app) }
            }
        }
        .task {
            // Cover palette (poster first; the backdrop only when there is no poster).
            guard let url = (item.posters + item.backdrops).compactMap({ $0 }).first else { return }
            _ = await ImagePipeline.shared.image(for: url, pixelWidth: 500)
            if let p = ImagePipeline.shared.palette(for: url) {
                withAnimation(.easeInOut(duration: 0.8)) {
                    cover = (p.dominant, p.vibrant)
                    cinema.ambient = p.vibrant
                }
            }
        }
        // The full trailer replaces the ambient one.
        .onChange(of: cinema.theater == nil) { _, closed in if !closed { trailerOn = false; trailerPlaying = false } }
    }

    // MARK: Hero

    private func hero(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            ZStack {
                RemoteImage(item.backdrops.isEmpty ? item.posters : item.backdrops, pixelWidth: 1920) { Cinema.ink }
                    .kenBurns(!trailerPlaying)
            }
                .frame(height: height + max(0, -offset))
                .offset(y: offset > 0 ? offset * 0.45 : offset)       // parallax down, stretch on overscroll
                .blur(radius: min(18, max(0, offset) / 30))
                .scaleEffect(heroSettled ? 1 : 1.08)
                .clipped()
                .overlay(BackdropFade())
                .frame(height: height, alignment: .top)

            // The trailer gets its own plain layer: web video inside blurred/scaled layers doesn't play.
            if trailerOn, let key = withTrailer.trailerKey {
                TrailerView(key: key, style: .ambient, muted: !sound) { s in
                    if s == "playing" { withAnimation(.easeInOut(duration: 1.4)) { trailerPlaying = true } }
                    if s == "ended" || s == "error" { withAnimation(.easeInOut(duration: 1.0)) { trailerPlaying = false; trailerOn = false } }
                }
                .frame(height: height)
                .clipped()
                .overlay(BackdropFade())
                .opacity(trailerPlaying ? max(0, 1 - max(0, offset) / (height * 0.6)) : 0)
                .allowsHitTesting(false)
            }

            VStack(alignment: .leading, spacing: 16) {
                LeavingNotice(item: item)
                if !item.available {
                    Text("NOT IN YOUR LIBRARY").font(Cinema.eyebrow).tracking(3).foregroundStyle(Cinema.ember)
                }
                TitleArt(item: item, size: 70, maxWidth: 640)
                if let t = details.tagline {
                    Text(t).font(.system(size: 18, weight: .regular, design: .serif)).italic().foregroundStyle(Cinema.paper.opacity(0.85))
                        .transition(.opacity)
                }
                HStack(spacing: 14) {
                    if let c = details.composite {
                        CompositeScore(score: c.score, sources: c.sources).transition(.opacity)
                    } else if let r = item.ratingText {
                        Label(r, systemImage: "star.fill").labelStyle(.titleAndIcon).foregroundStyle(Cinema.ember)
                    }
                    CinemaAwardsBadge(item: item)
                    Text(item.metaLine).foregroundStyle(Cinema.mist)
                    if let have = item.episodesHave, item.kind == .show, have > 0 {
                        Text("\(have) episode\(have == 1 ? "" : "s") to watch").foregroundStyle(Cinema.mist)
                    }
                }
                .font(Cinema.meta)
                if let o = item.overview {
                    Text(o).font(.system(size: 16)).lineSpacing(4).foregroundStyle(Cinema.paper.opacity(0.88))
                        .frame(maxWidth: 620, alignment: .leading).lineLimit(5)
                }
                HStack(spacing: 12) {
                    PlayButton(item: withTrailer)
                    if app.hasMediaServer && item.available, let key = withTrailer.trailerKey {
                        Button { withAnimation(Cinema.reveal) { cinema.theater = (key, item.title) } } label: { Label("Trailer", systemImage: "film") }
                            .buttonStyle(CinemaSecondaryButton())
                    }
                    if !item.available, app.seerr != nil, item.tmdbID != nil { requestButton }
                    Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { cinema.toggleList(item) } } label: {
                        Image(systemName: cinema.myList.contains(item.id) ? "checkmark" : "plus")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(CinemaIconButton(size: 44))
                    .help(cinema.myList.contains(item.id) ? "Remove from My List" : "Add to My List")
                    if item.available {
                        Menu {
                            Button("Delete Everywhere…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.button).buttonStyle(CinemaIconButton(size: 44)).menuIndicator(.hidden).fixedSize()
                    }
                    if trailerPlaying {
                        Button { sound.toggle() } label: { Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill") }
                            .buttonStyle(CinemaIconButton(size: 44))
                            .help(sound ? "Mute trailer" : "Play trailer sound")
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.top, 8)
            }
            .padding(.leading, 64)
            .padding(.bottom, 54)
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 30)
            .opacity(1 - min(1, max(0, offset) / (height * 0.7)))
        }
        .frame(height: height)
    }

    /// The item, upgraded with the trailer found by the request service.
    private var withTrailer: CinemaItem {
        var i = item
        if i.trailerKey == nil { i.trailerKey = details.trailerKey }
        return i
    }

    private var requestButton: some View {
        Button {
            guard let seerr = app.seerr, let tmdb = item.tmdbID else { return }
            requesting = true
            app.run("Asked for \(item.title) — it will appear here once it's ready") {
                defer { requesting = false }
                _ = try await seerr.client.request(tmdbId: tmdb, isMovie: item.kind == .movie,
                                                   seasons: item.kind == .show ? [] : [])
            }
        } label: { Label(requesting ? "Asking…" : "Ask for It", systemImage: "sparkles") }
        .buttonStyle(CinemaSecondaryButton())
        .disabled(requesting)
        .help("Request it through your request service")
    }

    // MARK: Episodes

    private var seasons: [Int] { Array(Set(episodes.map(\.seasonNumber))).filter { $0 > 0 }.sorted() }

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 22) {
                Text("Episodes").font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                ForEach(seasons, id: \.self) { s in
                    Button {
                        guard s != season else { return }
                        Sound.play(.tick)
                        seasonForward = s > (season ?? 0)
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { season = s }
                    } label: {
                        Text("Season \(s)").font(.system(size: 14, weight: season == s ? .bold : .medium))
                            .foregroundStyle(season == s ? Cinema.paper : Cinema.faint)
                            .padding(.vertical, 5)
                            .overlay(alignment: .bottom) {
                                if season == s {
                                    Capsule().fill(Cinema.ember).frame(height: 2).offset(y: 3)
                                        .matchedGeometryEffect(id: "season", in: seasonNS)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 64)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(episodes.filter { $0.seasonNumber == season }.sorted { $0.episodeNumber < $1.episodeNumber }) { e in
                        EpisodeTile(episode: e, fallback: item.backdrops, show: item)
                    }
                }
                .padding(.horizontal, 64)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.hidden)
            .id(season)
            .transition(.asymmetric(
                insertion: .modifier(active: SlideFade(dx: seasonForward ? 90 : -90), identity: SlideFade()),
                removal: .modifier(active: SlideFade(dx: seasonForward ? -90 : 90), identity: SlideFade())))
        }
    }

    private func loadEpisodes() async {
        guard case .sonarr(let id) = item.source, let store = app.allSonarr.first(where: { "s\($0.config.id)\(id)" == item.id }) ?? app.sonarr else { return }
        let list = (try? await store.client.episodes(seriesId: id, includeImages: true)) ?? []
        episodes = list
        // Start on the latest season that has something to watch.
        season = list.filter { ($0.hasFile ?? false) && $0.seasonNumber > 0 }.map(\.seasonNumber).max() ?? seasons.last
    }

    // MARK: Cast

    private var castSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Cast").font(Cinema.headline(24)).foregroundStyle(Cinema.paper).padding(.horizontal, 64)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 22) {
                    ForEach(details.cast) { c in
                        Button { cinema.path.append(PersonRef(id: c.id, name: c.name, profilePath: c.profilePath, role: c.character)) } label: {
                        VStack(spacing: 10) {
                            RemoteImage([TMDB.image(c.profilePath, "w185")], pixelWidth: 185) {
                                ZStack { Circle().fill(.white.opacity(0.08)); Text(String(c.name.prefix(1))).font(Cinema.headline(28)).foregroundStyle(Cinema.mist) }
                            }
                            .frame(width: 104, height: 104).clipShape(.circle)
                            .overlay(Circle().strokeBorder(.white.opacity(0.1)))
                            VStack(spacing: 2) {
                                Text(c.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.paper)
                                if let ch = c.character, !ch.isEmpty { Text(ch).font(.system(size: 12)).foregroundStyle(Cinema.faint) }
                            }
                            .multilineTextAlignment(.center).lineLimit(2)
                        }
                        .frame(width: 120)
                        .contentShape(.rect)
                        }
                        .buttonStyle(PressableStyle())
                        .help("See \(c.name)'s movies and shows")
                    }
                }
                .padding(.horizontal, 64)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("About").font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
            Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 10) {
                let genres = item.genres.isEmpty ? details.genres : item.genres
                if !genres.isEmpty { aboutRow("Genres", genres.joined(separator: ", ")) }
                if let y = item.year { aboutRow(item.kind == .movie ? "Released" : "First aired", String(y)) }
                if let n = item.network { aboutRow(item.kind == .movie ? "Studio" : "Network", n) }
                if item.kind == .movie, let r = item.runtime, r > 0 { aboutRow("Running time", "\(r) minutes") }
                if let c = item.certification, !c.isEmpty { aboutRow("Rated", c) }
            }
        }
        .padding(.horizontal, 64)
    }

    private func aboutRow(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.faint)
            Text(v).font(.system(size: 14)).foregroundStyle(Cinema.paper.opacity(0.9))
        }
    }
}

/// An episode still with its story; plays on a media server when available.
struct EpisodeTile: View {
    let episode: SonarrEpisode
    let fallback: [URL?]
    let show: CinemaItem
    @Environment(AppModel.self) private var app
    @State private var hover = false

    private var still: [URL?] {
        let shot = episode.images?.first { $0.coverType == "screenshot" }?.remoteUrl.flatMap(URL.init(string:))
        return [shot] + fallback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RemoteImage(still, pixelWidth: 600) { Cinema.ink.opacity(0.6) }
                    .frame(width: 300, height: 169).clipShape(.rect(cornerRadius: 10))
                    .saturation(episode.hasFile ?? false ? 1 : 0.2)
                    .brightness(episode.hasFile ?? false ? 0 : -0.15)
                if hover, episode.hasFile ?? false, app.hasMediaServer {
                    Image(systemName: "play.circle.fill").font(.system(size: 46)).foregroundStyle(Cinema.paper)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .scaleEffect(hover ? 1.03 : 1)
            .shadow(color: .black.opacity(0.4), radius: hover ? 20 : 8, y: 8)
            HStack(alignment: .firstTextBaseline) {
                Text("\(episode.episodeNumber). \(episode.title ?? "Episode \(episode.episodeNumber)")")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1)
                Spacer()
                if let r = episode.runtime, r > 0 { Text("\(r) min").font(.system(size: 12)).foregroundStyle(Cinema.faint) }
            }
            Text(episode.overview ?? (episode.hasFile ?? false ? "" : airText))
                .font(.system(size: 12)).foregroundStyle(Cinema.mist).lineLimit(3)
        }
        .frame(width: 300, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Episode \(episode.episodeNumber), \(episode.title ?? ""), \(episode.hasFile ?? false ? "available" : airText)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { play() }
        .onHover { h in withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { hover = h } }
        .onTapGesture { play() }
    }

    private var airText: String {
        guard let d = episode.airDateUtc else { return "Not available yet" }
        return d > .now ? "Airs \(d.formatted(.dateTime.month(.wide).day()))" : "Not in your library yet"
    }

    private func play() {
        guard episode.hasFile ?? false, app.hasMediaServer else { return }
        Task {
            guard let (showItem, server) = await CinemaPlayback.match(show, app: app),
                  let store = app.mediaServer(server) else { app.flash("This episode isn't on your media server yet.", .info); return }
            let seasons = (try? await store.provider.children(of: showItem.id)) ?? []
            guard let s = seasons.first(where: { $0.index == episode.seasonNumber }),
                  let ep = ((try? await store.provider.children(of: s.id)) ?? []).first(where: { $0.index == episode.episodeNumber }) else {
                app.flash("This episode isn't on your media server yet.", .info); return
            }
            app.play(ep, server: server)
        }
    }
}
