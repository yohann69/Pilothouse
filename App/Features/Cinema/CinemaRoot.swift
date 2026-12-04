import SwiftUI
import PilothouseKit
import PilothouseUI

/// Shared state of the Library experience.
@Observable @MainActor
final class CinemaState {
    enum Tab: String, CaseIterable, Identifiable { case home, explore, movies, shows, music, myList, search
        var id: String { rawValue }
        var title: String {
            switch self { case .home: String(localized: "Home"); case .explore: String(localized: "Explore"); case .movies: String(localized: "Movies"); case .shows: String(localized: "Shows"); case .music: String(localized: "Music"); case .myList: String(localized: "My List"); case .search: String(localized: "Search") }
        }
    }
    var tab: Tab = .home
    /// In-place search (top bar field + results over the page).
    var searchOpen = false
    var searchQuery = ""
    var searchMove = 0        // keyboard ↑↓ ticks, read by the results panel
    var searchSubmit = 0      // Return presses
    /// Direction of the last tab change (pages slide the way you moved along the tab bar).
    var tabForward = true
    var path = NavigationPath()
    var theater: (key: String, title: String)?
    var ambient: Color = Cinema.ember.opacity(0.6)
    var scrolled = false
    let index = MediaIndex()
    /// Titles saved with "My List", by id.
    var myList: [String] = UserDefaults.standard.stringArray(forKey: "cinema.myList") ?? [] {
        didSet { UserDefaults.standard.set(myList, forKey: "cinema.myList") }
    }

    /// A card's artwork flying into the title page.
    struct Flight: Equatable { let item: CinemaItem; let from: CGRect; var fromBackdrop = false }
    var flight: Flight?
    /// Set while a page is being entered from a flight, so it appears already in place (no second intro).
    var arrivedByFlight: String?
    /// Where you were on the Explore wall.
    var exploreCamera: CGPoint?

    func open(_ item: CinemaItem) { Sound.play(.open); path.append(item) }

    /// Opens a title with the artwork flying from the card that was clicked.
    func open(_ item: CinemaItem, from rect: CGRect, backdrop: Bool = false) {
        guard rect.width > 0 else { open(item); return }
        Sound.play(.open)
        flight = Flight(item: item, from: rect, fromBackdrop: backdrop)
    }
    func back() {
        guard !path.isEmpty else { return }
        Sound.play(.back)
        withAnimation(Cinema.glide) { path.removeLast() }
    }
    func toggleList(_ item: CinemaItem) {
        Sound.play(.pop)
        if let i = myList.firstIndex(of: item.id) { myList.remove(at: i) } else { myList.insert(item.id, at: 0) }
    }
}

/// Library mode: a full-window, media-first experience with its own navigation (no sidebar, no glass).
struct CinemaRoot: View {
    @Environment(AppModel.self) private var app
    @State private var cinema = CinemaState()
    @Namespace private var tabNS

    var body: some View {
        ZStack(alignment: .top) {
            AmbientGlow(color: cinema.ambient)
            NavigationStack(path: $cinema.path) {
                Group {
                    switch cinema.tab {
                    case .home: CinemaHome()
                    case .explore: ExploreWall()
                    case .movies: CinemaBrowse(kind: .movie)
                    case .shows: CinemaBrowse(kind: .show)
                    case .music: CinemaMusic()
                    case .myList: CinemaMyList()
                    case .search: CinemaSearch()
                    }
                }
                .id(cinema.tab)
                .transition(.asymmetric(
                    insertion: .modifier(active: SlideFade(dx: cinema.tabForward ? 70 : -70), identity: SlideFade()),
                    removal: .modifier(active: SlideFade(dx: cinema.tabForward ? -70 : 70, scale: 0.97), identity: SlideFade())))
                .navigationDestination(for: PersonRef.self) {
                    CinemaPersonView(ref: $0)
                        .pageEntrance()
                        .navigationBarBackButtonHidden(true)
                        .background { PageBackdrop() }
                        .toolbar(removing: .title)
                        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                }
                .navigationDestination(for: MusicRef.self) {
                    MusicPage(ref: $0)
                        .pageEntrance()
                        .navigationBarBackButtonHidden(true)
                        .background { PageBackdrop() }
                        .toolbar(removing: .title)
                        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                }
                .navigationDestination(for: HistoryRoute.self) { _ in
                    CinemaHistory()
                        .navigationBarBackButtonHidden(true)
                        .background { PageBackdrop() }
                        .toolbar(removing: .title)
                        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                }
                .navigationDestination(for: CinemaItem.self) {
                    CinemaTitleView(item: $0)
                        .navigationBarBackButtonHidden(true)
                        .background { PageBackdrop() }
                        .toolbar(removing: .title)
                        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                }
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            }
            .scrollContentBackground(.hidden)
            .background(.clear)
            if cinema.searchOpen {
                CinemaSearchPanel().zIndex(8)
            }
            topBar.zIndex(9)
            if let f = cinema.flight {
                FlightOverlay(flight: f) {
                    cinema.arrivedByFlight = f.item.id
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { cinema.path.append(f.item) }   // no slide under the flying artwork
                } done: {
                    cinema.flight = nil
                }
                .zIndex(20)
            }
            MiniPlayer()
                .frame(maxHeight: .infinity, alignment: .bottom)
                .opacity(MusicPlayer.shared.expanded ? 0 : 1)
                .animation(Cinema.glide, value: MusicPlayer.shared.current == nil)
                .zIndex(5)
            if MusicPlayer.shared.expanded {
                NowPlayingView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(15)
            }
            if let t = cinema.theater {
                TheaterOverlay(key: t.key, title: t.title) { cinema.theater = nil }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .coordinateSpace(.named("cinema"))
        .onChange(of: app.pendingCinemaItem) { _, item in
            guard let item else { return }
            app.pendingCinemaItem = nil
            cinema.path = NavigationPath()
            cinema.open(item)
        }
        .background(MouseBackButton { cinema.back() })
        .swipeBack(enabled: !cinema.path.isEmpty && cinema.flight == nil && !MusicPlayer.shared.expanded) { cinema.back() }
        .environment(cinema)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .task {
            // Keep watch state fresh while Library mode is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(cinema.index.loadedAt == nil ? 1 : 60))
                cinema.index.invalidate()
                await cinema.index.load(app)
            }
        }
        .task {
            await CinemaLoader.refresh(app)
            SpotlightIndex.update(app)
            MaintainerrHub.shared.configure(app.instances(.maintainerr).first)
            await MaintainerrHub.shared.load()
            await cinema.index.load(app)
            #if DEBUG
            // Screenshot automation: PILOTHOUSE_CINEMA=title|movies|shows|search|mylist opens that screen.
            if let v = ProcessInfo.processInfo.environment["PILOTHOUSE_CINEMA"], v.hasPrefix("title:") {
                let q = String(v.dropFirst(6))
                if let i = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).first(where: { $0.title.localizedCaseInsensitiveContains(q) }) { cinema.open(i) }
            }
            switch ProcessInfo.processInfo.environment["PILOTHOUSE_CINEMA"] {
            case "title": if let i = CinemaCatalog.spotlight(app).first { cinema.open(i) }
            case "show": if let i = CinemaCatalog.shows(app).first(where: \.available) { cinema.open(i) }
            case "movies": cinema.tab = .movies
            case "explore": cinema.tab = .explore
            case "shows": cinema.tab = .shows
            case "search": cinema.searchOpen = true
            case "mylist": cinema.tab = .myList
            case "history": cinema.tab = .myList; cinema.path.append(HistoryRoute())
            case "music": cinema.tab = .music
            default: break
            }
            #endif
        }
        .overlay(alignment: .bottom) { ToastOverlay() }
    }

    private var topBar: some View {
        HStack(spacing: 28) {
            Text("Pilothouse")
                .font(.system(size: 20, weight: .heavy, design: .serif))
                .foregroundStyle(Cinema.paper)
                .padding(.leading, 82)   // clear the traffic lights
                .onTapGesture { go(.home) }
            HStack(spacing: 22) {
                ForEach(CinemaState.Tab.allCases.filter { $0 != .search && ($0 != .music || !MusicLibraries.all(app).isEmpty) }) { t in
                    Button { go(t) } label: {
                        Text(t.title)
                            .font(.system(size: 14, weight: cinema.tab == t && cinema.path.isEmpty ? .bold : .medium))
                            .foregroundStyle(cinema.tab == t && cinema.path.isEmpty ? Cinema.paper : Cinema.mist)
                            .padding(.vertical, 6)
                            .overlay(alignment: .bottom) {
                                if cinema.tab == t && cinema.path.isEmpty {
                                    Capsule().fill(Cinema.ember).frame(height: 2).offset(y: 4)
                                        .matchedGeometryEffect(id: "tab", in: tabNS)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
            if cinema.searchOpen {
                CinemaSearchField(namespace: tabNS)
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity))
            } else {
                Button { openSearch() } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.paper)
                        .matchedGeometryEffect(id: "search.icon", in: tabNS)
                        .frame(width: 34, height: 34)
                        .background {
                            Capsule().fill(.black.opacity(0.4)).overlay(Capsule().strokeBorder(.white.opacity(0.22)))
                                .matchedGeometryEffect(id: "search.pill", in: tabNS)
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .help("Search (⌘F)")
                .accessibilityLabel("Search")
            }
            Button { withAnimation(Motion.bold) { app.toggleMode() } } label: {
                Label("Manage", systemImage: "slider.horizontal.3").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(CinemaSecondaryButton())
            .help("Switch to Manage mode (⇧⌘M)")
            .padding(.trailing, 22)
        }
        .frame(height: 60)
        .background {
            // Solid behind the controls once content scrolls under them, then a soft fade.
            let strong = cinema.scrolled || !cinema.path.isEmpty
            LinearGradient(stops: [.init(color: Cinema.ink.opacity(strong ? 0.97 : 0.65), location: 0),
                                   .init(color: Cinema.ink.opacity(strong ? 0.9 : 0.4), location: 0.5),
                                   .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 120).frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.3), value: cinema.scrolled)
        }
        .overlay(alignment: .leading) {
            if !cinema.path.isEmpty {
                Button { cinema.back() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(CinemaIconButton(size: 36))
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back")
                    .padding(.leading, 64)
                    .offset(y: 58)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(Cinema.glide, value: cinema.path.isEmpty)
    }

    private func openSearch() {
        Sound.play(.tick)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { cinema.searchOpen = true }
    }

    private func go(_ t: CinemaState.Tab) {
        if t == .search { openSearch(); return }
        Sound.play(.tick)
        let order = CinemaState.Tab.allCases
        cinema.tabForward = (order.firstIndex(of: t) ?? 0) >= (order.firstIndex(of: cinema.tab) ?? 0)
        withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) {
            cinema.path = NavigationPath()
            cinema.tab = t
        }
    }
}

/// Opaque base for pages pushed on the stack (the page below must not show through), with the same ambient light.
struct PageBackdrop: View {
    @Environment(CinemaState.self) private var cinema
    var body: some View {
        ZStack { Cinema.ink; AmbientGlow(color: cinema.ambient) }.ignoresSafeArea()
    }
}

/// Keeps the library data fresh while Library mode is visible.
@MainActor
enum CinemaLoader {
    static func refresh(_ app: AppModel) async {
        let radarr = app.allRadarr, sonarr = app.allSonarr, servers = app.allMediaServers
        await withTaskGroup(of: Void.self) { g in
            for s in radarr { g.addTask { await s.load() } }
            for s in sonarr { g.addTask { await s.load() } }
            for s in servers { g.addTask { await s.load() } }
        }
    }
}


/// The artwork leaves its card and grows into the title page's hero, morphing poster → backdrop.
struct FlightOverlay: View {
    let flight: CinemaState.Flight
    var arrive: () -> Void
    var done: () -> Void
    @State private var progress: CGFloat = 0
    @State private var fade = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let target = CGRect(x: 0, y: 0, width: geo.size.width, height: max(560, geo.size.height * 0.9))
            let r = interpolate(flight.from, target, progress)
            ZStack {
                if !flight.fromBackdrop {
                    // The portrait poster hands over to the backdrop early, before the frame gets wide.
                    RemoteImage(flight.item.posters, pixelWidth: 500) { Cinema.ink }
                        .opacity(max(0, 1 - progress * 2.2))
                }
                RemoteImage(flight.item.backdrops.isEmpty ? flight.item.posters : flight.item.backdrops, pixelWidth: 1920) { Color.clear }
                    .opacity(flight.fromBackdrop ? 1 : min(1, progress * 2.2))
            }
            .frame(width: r.width, height: r.height)
            .overlay(BackdropFade().opacity(progress))             // lands looking exactly like the page's hero
            .clipShape(.rect(cornerRadius: 12 * (1 - progress)))
            .shadow(color: .black.opacity(0.6 * (1 - progress)), radius: 30, y: 20)
            .position(x: r.midX, y: r.midY)
            .opacity(fade ? 0 : 1)
            // Dim the page behind while the artwork travels.
            .background(Cinema.ink.opacity(0.55 * progress * (fade ? 0 : 1)).ignoresSafeArea().allowsHitTesting(false))
        }
        .allowsHitTesting(!fade)
        .task {
            if reduceMotion { arrive(); done(); return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.86)) { progress = 1 }
            try? await Task.sleep(for: .milliseconds(380))
            arrive()
            try? await Task.sleep(for: .milliseconds(320))
            withAnimation(.easeInOut(duration: 0.45)) { fade = true }
            try? await Task.sleep(for: .milliseconds(460))
            done()
        }
    }

    private func interpolate(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }
}


/// The mouse's "back" side button (button 4) navigates back, like in a browser.
struct MouseBackButton: NSViewRepresentable {
    var action: () -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.view = v
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak c = context.coordinator] e in
            guard let c, e.buttonNumber == 3, e.window === c.view?.window else { return e }
            c.action(); return nil
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { context.coordinator.action = action }
    static func dismantleNSView(_ v: NSView, coordinator: Coordinator) { if let m = coordinator.monitor { NSEvent.removeMonitor(m) } }
    func makeCoordinator() -> Coordinator { Coordinator(action: action) }
    final class Coordinator { var action: () -> Void; weak var view: NSView?; var monitor: Any?; init(action: @escaping () -> Void) { self.action = action } }
}
