import SwiftUI
import PilothouseKit
import PilothouseUI

/// Shared state of the Library experience.
@Observable @MainActor
final class CinemaState {
    enum Tab: String, CaseIterable, Identifiable { case home, explore, movies, shows, myList, search
        var id: String { rawValue }
        var title: String {
            switch self { case .home: "Home"; case .explore: "Explore"; case .movies: "Movies"; case .shows: "Shows"; case .myList: "My List"; case .search: "Search" }
        }
    }
    var tab: Tab = .home
    var path = NavigationPath()
    var theater: (key: String, title: String)?
    var ambient: Color = Cinema.ember.opacity(0.6)
    var scrolled = false
    /// Titles saved with "My List", by id.
    var myList: [String] = UserDefaults.standard.stringArray(forKey: "cinema.myList") ?? [] {
        didSet { UserDefaults.standard.set(myList, forKey: "cinema.myList") }
    }

    func open(_ item: CinemaItem) { path.append(item) }
    func toggleList(_ item: CinemaItem) {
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
                    case .myList: CinemaMyList()
                    case .search: CinemaSearch()
                    }
                }
                .id(cinema.tab)
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
                .navigationDestination(for: CinemaItem.self) {
                    CinemaTitleView(item: $0)
                        .navigationBarBackButtonHidden(true)
                        .toolbar(removing: .title)
                        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                }
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            }
            .scrollContentBackground(.hidden)
            .background(.clear)
            topBar
            if let t = cinema.theater {
                TheaterOverlay(key: t.key, title: t.title) { cinema.theater = nil }
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .environment(cinema)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .task {
            await CinemaLoader.refresh(app)
            #if DEBUG
            // Screenshot automation: PILOTHOUSE_CINEMA=title|movies|shows|search|mylist opens that screen.
            switch ProcessInfo.processInfo.environment["PILOTHOUSE_CINEMA"] {
            case "title": if let i = CinemaCatalog.spotlight(app).first { cinema.open(i) }
            case "show": if let i = CinemaCatalog.shows(app).first(where: \.available) { cinema.open(i) }
            case "movies": cinema.tab = .movies
            case "explore": cinema.tab = .explore
            case "shows": cinema.tab = .shows
            case "search": cinema.tab = .search
            case "mylist": cinema.tab = .myList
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
                ForEach(CinemaState.Tab.allCases.filter { $0 != .search }) { t in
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
            Button { go(.search) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(CinemaIconButton(size: 34))
                .keyboardShortcut("f", modifiers: .command)
                .help("Search")
            Button { withAnimation(Motion.bold) { app.toggleMode() } } label: {
                Label("Manage", systemImage: "slider.horizontal.3").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(CinemaSecondaryButton())
            .help("Switch to Manage mode (⇧⌘M)")
            .padding(.trailing, 22)
        }
        .frame(height: 60)
        .background {
            LinearGradient(colors: [Cinema.ink.opacity(cinema.scrolled || !cinema.path.isEmpty ? 0.92 : 0.65), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 110).frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.3), value: cinema.scrolled)
        }
        .overlay(alignment: .leading) {
            if !cinema.path.isEmpty {
                Button { withAnimation(Cinema.glide) { cinema.path.removeLast() } } label: { Image(systemName: "chevron.left") }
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

    private func go(_ t: CinemaState.Tab) {
        withAnimation(Cinema.glide) {
            cinema.path = NavigationPath()
            cinema.tab = t
        }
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
