import SwiftUI
import PilothouseKit
import PilothouseUI

/// "Movies" / "Shows": an editorial wall of posters with genre filters.
struct CinemaBrowse: View {
    let kind: CinemaItem.Kind
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var genre: String?
    @AppStorage("cinema.browseSort") private var sort = Sort.added
    @State private var shown = false

    enum Sort: String, CaseIterable, Identifiable { case added = "Recently Added", title = "A–Z", rating = "Top Rated", year = "Newest"
        var id: String { rawValue }
    }

    private var all: [CinemaItem] {
        (kind == .movie ? CinemaCatalog.movies(app) : CinemaCatalog.shows(app)).filter(\.available)
    }
    private var genres: [String] {
        var c: [String: Int] = [:]
        for i in all { for g in i.genres { c[g, default: 0] += 1 } }
        return c.sorted { $0.value > $1.value }.prefix(12).map(\.key)
    }
    private var items: [CinemaItem] {
        let f = genre.map { g in all.filter { $0.genres.contains(g) } } ?? all
        switch sort {
        case .added: return f.sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
        case .title: return f.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .rating: return f.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }
        case .year: return f.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .firstTextBaseline) {
                    Text(kind == .movie ? "Movies" : "Shows").font(Cinema.display(52)).foregroundStyle(Cinema.paper)
                    Text("\(items.count)").font(Cinema.headline(22)).foregroundStyle(Cinema.faint)
                    Spacer()
                    Menu {
                        Picker("Sort", selection: $sort) { ForEach(Sort.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                    } label: {
                        Label(sort.rawValue, systemImage: "arrow.up.arrow.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.paper)
                    }
                    .menuStyle(.button).buttonStyle(CinemaSecondaryButton()).fixedSize()
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        genreChip(nil, "All")
                        ForEach(genres, id: \.self) { genreChip($0, $0) }
                    }
                }
                .scrollIndicators(.hidden)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 210), spacing: 24, alignment: .top)], spacing: 34) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        CinemaPoster(item: item, width: 160)
                            .opacity(shown ? 1 : 0)
                            .offset(y: shown ? 0 : 26)
                            .animation(Cinema.reveal.delay(min(Double(i), 18) * 0.025), value: shown)
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                // Filtering and sorting move the posters to their new places instead of redrawing the wall.
                .animation(.spring(response: 0.55, dampingFraction: 0.85), value: genre)
                .animation(.spring(response: 0.55, dampingFraction: 0.85), value: sort)
            }
            .padding(.horizontal, 64)
            .padding(.top, 96)
            .padding(.bottom, 80)
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 40 } action: { _, v in cinema.scrolled = v }
        .onAppear { shown = true }

    }

    private func genreChip(_ g: String?, _ label: String) -> some View {
        Button { withAnimation(Cinema.glide) { genre = g } } label: {
            Text(label).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(genre == g ? Cinema.ink : Cinema.paper)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(genre == g ? AnyShapeStyle(Cinema.paper) : AnyShapeStyle(.white.opacity(0.1)), in: .capsule)
        }
        .buttonStyle(.plain)
    }
}

/// "My List": titles you saved for later.
struct CinemaMyList: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema

    var body: some View {
        let all = CinemaCatalog.movies(app) + CinemaCatalog.shows(app)
        let saved = cinema.myList.compactMap { id in all.first { $0.id == id } }
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .firstTextBaseline) {
                    Text("My List").font(Cinema.display(52)).foregroundStyle(Cinema.paper)
                    Spacer()
                    if app.hasMediaServer {
                        Button { Sound.play(.open); cinema.path.append(HistoryRoute()) } label: {
                            Label("History", systemImage: "clock.arrow.circlepath").font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(CinemaSecondaryButton())
                        .help("What you watched, by day, with your stats")
                    }
                }
                if saved.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Nothing saved yet.").font(Cinema.headline(22)).foregroundStyle(Cinema.mist)
                        Text("Press  +  on any title to keep it here for movie night.").font(.system(size: 15)).foregroundStyle(Cinema.faint)
                    }
                    .padding(.top, 30)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 210), spacing: 24, alignment: .top)], spacing: 34) {
                        ForEach(saved) { CinemaPoster(item: $0, width: 160) }
                    }
                }
            }
            .padding(.horizontal, 64).padding(.top, 96).padding(.bottom, 80)
        }
        .scrollIndicators(.hidden)
    }
}

/// Search across your library first, then everything else (request service).
struct CinemaSearch: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var query = ""
    @State private var others: [CinemaItem] = []
    @State private var searching = false
    @FocusState private var focused: Bool

    private var mine: [CinemaItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.genres.contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                TextField("", text: $query, prompt: Text("What do you feel like watching?").foregroundStyle(Cinema.faint))
                    .textFieldStyle(.plain)
                    .font(Cinema.display(44))
                    .foregroundStyle(Cinema.paper)
                    .focused($focused)
                    .padding(.bottom, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(Cinema.paper.opacity(focused ? 0.5 : 0.15)).frame(height: 1) }
                if !mine.isEmpty {
                    section("In Your Library", mine)
                }
                if !others.isEmpty {
                    section("More to Discover", others)
                }
                if searching && others.isEmpty {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Looking everywhere…") }
                        .font(.system(size: 15)).foregroundStyle(Cinema.mist)
                } else if !query.isEmpty && mine.isEmpty && others.isEmpty {
                    Text("Nothing found for “\(query)”.").font(Cinema.headline(20)).foregroundStyle(Cinema.mist)
                }
            }
            .padding(.horizontal, 64).padding(.top, 110).padding(.bottom, 80)
        }
        .scrollIndicators(.hidden)
        .onAppear { focused = true }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2, let seerr = app.seerr else { others = []; searching = false; return }
            searching = true
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let results = (try? await seerr.client.search(q).results) ?? []
            guard !Task.isCancelled else { return }
            searching = false
            let mineIDs = Set(mine.compactMap(\.tmdbID))
            withAnimation(Cinema.glide) {
                others = results.filter { ($0.mediaType == "movie" || $0.mediaType == "tv") && !mineIDs.contains($0.id) && $0.posterPath != nil }
                    .map { CinemaCatalog.item(for: $0, in: app) }.filter { !$0.available }
            }
        }
    }

    private func section(_ title: String, _ items: [CinemaItem]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(LocalizedStringKey(title)).font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 22, alignment: .top)], spacing: 30) {
                ForEach(items.prefix(40)) { CinemaPoster(item: $0, width: 150) }
            }
        }
    }
}
