import SwiftUI
import PilothouseKit
import PilothouseUI

/// Search that opens in place: the top bar's magnifier becomes a focused field and the results drop down
/// over the current page (library matches instantly, then people and titles to discover). Arrow keys move,
/// Return opens, Escape or a click outside closes. Nothing else on screen changes.
struct CinemaSearchField: View {
    @Environment(CinemaState.self) private var cinema
    var namespace: Namespace.ID
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var cinema = cinema
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.mist)
                .matchedGeometryEffect(id: "search.icon", in: namespace)
            TextField("", text: $cinema.searchQuery, prompt: Text("Movies, shows, people…").foregroundStyle(Cinema.faint))
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Cinema.paper)
                .focused($focused)
                .onSubmit { cinema.searchSubmit += 1 }
                .onKeyPress(.downArrow) { cinema.searchMove += 1; return .handled }
                .onKeyPress(.upArrow) { cinema.searchMove -= 1; return .handled }
                .onKeyPress(.escape) { close(); return .handled }
            if !cinema.searchQuery.isEmpty {
                Button { cinema.searchQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Cinema.mist).accessibilityLabel("Clear search")
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .frame(width: 420, height: 36)
        .background {
            Capsule().fill(.white.opacity(0.12))
                .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.35 : 0.15)))
                .matchedGeometryEffect(id: "search.pill", in: namespace)
        }
        .animation(.easeOut(duration: 0.15), value: cinema.searchQuery.isEmpty)
        // Focus right away, also when the field appears in the middle of an animation.
        .onAppear { focused = true; DispatchQueue.main.async { focused = true } }
        .onChange(of: cinema.searchOpen) { _, open in if open { focused = true } }
    }

    private func close() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { cinema.searchOpen = false }
    }
}

struct CinemaSearchPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var discover: [CinemaItem] = []
    @State private var people: [PersonRef] = []
    @State private var searching = false
    @State private var selection = 0
    @AppStorage("cinema.recentSearches") private var recentRaw = ""

    private var query: String { cinema.searchQuery.trimmingCharacters(in: .whitespaces) }
    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }

    private var library: [CinemaItem] {
        guard !query.isEmpty else { return [] }
        let all = CinemaCatalog.movies(app) + CinemaCatalog.shows(app)
        // Titles that start with the query first, then the ones that contain it, then genre matches.
        let starts = all.filter { $0.title.lowercased().hasPrefix(query.lowercased()) }
        let contains = all.filter { !$0.title.lowercased().hasPrefix(query.lowercased()) && $0.title.localizedCaseInsensitiveContains(query) }
        let genre = all.filter { i in !i.title.localizedCaseInsensitiveContains(query) && i.genres.contains { $0.localizedCaseInsensitiveContains(query) } }
        return Array((starts + contains + genre).prefix(12))
    }

    /// Everything that can be selected with the keyboard, in display order.
    private var selectable: [Hit] {
        library.prefix(8).map { .title($0) } + people.prefix(6).map { .person($0) } + discover.prefix(12).map { .title($0) }
    }

    enum Hit: Identifiable {
        case title(CinemaItem), person(PersonRef)
        var id: String { switch self { case .title(let i): "t" + i.id; case .person(let p): "p\(p.id)" } }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Dim the page; a click outside closes.
            Color.black.opacity(0.55).ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { close() }
            panel
                .frame(maxWidth: 860)
                .padding(.top, 70)
                .padding(.horizontal, 40)
                .transition(.asymmetric(insertion: .scale(scale: 0.96, anchor: .top).combined(with: .opacity),
                                        removal: .opacity))
        }
        .task(id: query) { await search() }
        .onChange(of: query) { selection = 0 }
        .onChange(of: cinema.searchMove) { old, new in
            let n = selectable.count
            guard n > 0 else { return }
            withAnimation(.easeOut(duration: 0.12)) { selection = (selection + (new > old ? 1 : -1) + n) % n }
        }
        .onChange(of: cinema.searchSubmit) {
            if selectable.indices.contains(selection) { choose(selectable[selection]) }
            else if !query.isEmpty { remember(query) }
        }
    }

    private var panel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if query.isEmpty {
                        idle
                    } else {
                        if !library.isEmpty {
                            section("In Your Library") {
                                ForEach(Array(library.prefix(8).enumerated()), id: \.element.id) { n, i in
                                    titleRow(i, index: n)
                                }
                            }
                        }
                        if !people.isEmpty {
                            section("People") {
                                ScrollView(.horizontal) {
                                    HStack(spacing: 16) {
                                        ForEach(Array(people.prefix(6).enumerated()), id: \.element.id) { n, p in
                                            personBubble(p, index: library.prefix(8).count + n)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .scrollIndicators(.hidden)
                            }
                        }
                        if !discover.isEmpty {
                            section("More to Discover") {
                                ForEach(Array(discover.prefix(12).enumerated()), id: \.element.id) { n, i in
                                    titleRow(i, index: library.prefix(8).count + people.prefix(6).count + n)
                                }
                            }
                        }
                        if searching && discover.isEmpty && people.isEmpty {
                            HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Looking everywhere…") }
                                .font(.system(size: 14)).foregroundStyle(Cinema.mist).padding(.horizontal, 6)
                        } else if !searching && library.isEmpty && discover.isEmpty && people.isEmpty {
                            Text("Nothing found for “\(query)”.").font(Cinema.headline(19)).foregroundStyle(Cinema.mist).padding(6)
                        }
                    }
                }
                .padding(18)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 620)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selection) { _, s in
                if selectable.indices.contains(s) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(selectable[s].id, anchor: .center) } }
            }
        }
        .background(Cinema.ink.opacity(0.92), in: .rect(cornerRadius: 22))
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.6), radius: 40, y: 20)
    }

    /// Before typing: recent searches and a few genres from your library.
    private var idle: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !recents.isEmpty {
                section("Recent") {
                    chips(recents) { cinema.searchQuery = $0 }
                }
            }
            let genres = Array(Dictionary(grouping: (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).flatMap(\.genres), by: { $0 })
                .sorted { $0.value.count > $1.value.count }.prefix(10).map(\.key))
            if !genres.isEmpty {
                section("Browse by Genre") { chips(genres) { cinema.searchQuery = $0 } }
            }
            Text("Type a title, a person or a genre. ↑↓ to move, Return to open, Esc to close.")
                .font(.system(size: 12)).foregroundStyle(Cinema.faint).padding(.horizontal, 6)
        }
    }

    private func chips(_ items: [String], tap: @escaping (String) -> Void) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { s in
                Button { tap(s) } label: {
                    Text(s).font(.system(size: 13, weight: .medium)).foregroundStyle(Cinema.paper)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.white.opacity(0.08), in: .capsule)
                }
                .buttonStyle(PressableStyle())
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title)).font(Cinema.eyebrow).foregroundStyle(Cinema.faint).padding(.horizontal, 6)
            content()
        }
    }

    private func titleRow(_ i: CinemaItem, index: Int) -> some View {
        let selected = index == selection
        return Button { choose(.title(i)) } label: {
            HStack(spacing: 12) {
                RemoteImage(i.posters, pixelWidth: 120) { PosterFallback(item: i) }
                    .frame(width: 34, height: 51).clipShape(.rect(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 2) {
                    highlighted(i.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text([i.year.map(String.init), i.kind == .movie ? String(localized: "Movie") : String(localized: "Series"), i.genres.first]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12)).foregroundStyle(Cinema.faint)
                }
                Spacer()
                if i.available {
                    Label("Play", systemImage: "play.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Cinema.ember)
                        .labelStyle(.iconOnly).opacity(selected ? 1 : 0.6)
                }
                Image(systemName: "return").font(.system(size: 11, weight: .bold)).foregroundStyle(Cinema.faint).opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(selected ? Color.white.opacity(0.1) : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id("t" + i.id)
        .onHover { if $0 { selection = index } }
    }

    private func personBubble(_ p: PersonRef, index: Int) -> some View {
        let selected = index == selection
        return Button { choose(.person(p)) } label: {
            VStack(spacing: 6) {
                RemoteImage([TMDB.image(p.profilePath, "w185")], pixelWidth: 185) {
                    Image(systemName: "person.fill").font(.system(size: 26)).foregroundStyle(Cinema.faint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.06))
                }
                .frame(width: 64, height: 64).clipShape(.circle)
                .overlay(Circle().strokeBorder(selected ? Cinema.ember : .white.opacity(0.1), lineWidth: selected ? 2 : 1))
                .scaleEffect(selected ? 1.06 : 1)
                Text(p.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Cinema.paper).lineLimit(1).frame(width: 84)
                if let r = p.role { Text(r).font(.system(size: 10)).foregroundStyle(Cinema.faint).lineLimit(1).frame(width: 84) }
            }
        }
        .buttonStyle(.plain)
        .id("p\(p.id)")
        .onHover { if $0 { selection = index } }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: selected)
    }

    /// The query in bold inside the title.
    private func highlighted(_ title: String) -> Text {
        guard let r = title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return Text(title).foregroundStyle(Cinema.paper) }
        return Text(title[..<r.lowerBound]).foregroundStyle(Cinema.mist)
            + Text(title[r]).foregroundStyle(Cinema.paper).bold()
            + Text(title[r.upperBound...]).foregroundStyle(Cinema.mist)
    }

    private func search() async {
        guard query.count >= 2, let seerr = app.seerr else { discover = []; people = []; searching = false; return }
        searching = true
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let results = (try? await seerr.client.search(query).results) ?? []
        guard !Task.isCancelled else { return }
        let mine = Set(library.compactMap(\.tmdbID))
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            searching = false
            people = results.filter { $0.mediaType == "person" }.prefix(6)
                .map { PersonRef(id: $0.id, name: $0.displayTitle, profilePath: $0.profilePath, role: nil) }
            discover = results.filter { ($0.mediaType == "movie" || $0.mediaType == "tv") && !mine.contains($0.id) && $0.posterPath != nil }
                .map { CinemaCatalog.item(for: $0, in: app) }
        }
    }

    private func choose(_ hit: Hit) {
        remember(query)
        close()
        switch hit {
        case .title(let i): cinema.open(i)
        case .person(let p): Sound.play(.open); cinema.path.append(p)
        }
    }

    private func remember(_ q: String) {
        guard !q.isEmpty else { return }
        recentRaw = ([q] + recents.filter { $0.caseInsensitiveCompare(q) != .orderedSame }).prefix(8).joined(separator: "\n")
    }

    private func close() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { cinema.searchOpen = false }
    }
}
