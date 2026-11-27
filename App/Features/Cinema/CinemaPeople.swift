import SwiftUI
import PilothouseKit
import PilothouseUI

/// Navigation target for an actor, director, writer…
struct PersonRef: Hashable {
    let id: Int
    let name: String
    var profilePath: String?
    var role: String?
}

// MARK: - Ratings

/// Every score we know, as little gauges in each source's colours. Click opens the source.
struct RatingsStrip: View {
    let scores: [RatingScore]
    @State private var shown = false

    var body: some View {
        HStack(spacing: 18) {
            ForEach(Array(scores.enumerated()), id: \.element.id) { i, s in
                RatingGauge(score: s, shown: shown)
                    .animation(.spring(response: 0.7, dampingFraction: 0.8).delay(Double(i) * 0.07), value: shown)
            }
        }
        .onAppear { shown = true }
    }
}

struct RatingGauge: View {
    let score: RatingScore
    var shown: Bool
    @State private var hover = false

    var body: some View {
        Button { if let u = score.url { NSWorkspace.shared.open(u) } } label: {
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(.white.opacity(0.12), lineWidth: 3.5)
                    Circle().trim(from: 0, to: shown ? score.fraction : 0)
                        .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(short).font(.system(size: 10, weight: .heavy)).foregroundStyle(Cinema.paper)
                }
                .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(score.display).font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(Cinema.paper)
                    Text(score.label ?? score.source.rawValue).font(.system(size: 10, weight: .medium)).foregroundStyle(Cinema.faint).lineLimit(1)
                }
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(.white.opacity(hover ? 0.08 : 0), in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .help(helpText)
    }

    private var helpText: String {
        var t = "\(score.source.rawValue): \(score.display)" + (score.scale == 100 ? "" : " / \(Int(score.scale))")
        if let v = score.votes { t += " · \(v.formatted()) votes" }
        return t + (score.url != nil ? " — click to open" : "")
    }

    private var short: String {
        switch score.source {
        case .tmdb: "TMDB"; case .imdb: "IMDb"; case .rottenCritics: "RT"; case .rottenAudience: "🍿"
        case .metacritic: "MC"; case .letterboxd: "LB"; case .allocinePress: "AC"; case .allocineAudience: "AC"; case .trakt: "TR"
        }
    }

    private var color: Color {
        switch score.source {
        case .tmdb: Color(red: 0.0, green: 0.82, blue: 0.62)
        case .imdb: Color(red: 0.96, green: 0.77, blue: 0.09)
        case .rottenCritics: score.value >= 60 ? Color(red: 0.98, green: 0.27, blue: 0.16) : Color(red: 0.45, green: 0.72, blue: 0.2)
        case .rottenAudience: Color(red: 0.98, green: 0.56, blue: 0.16)
        case .metacritic: score.value >= 61 ? Color(red: 0.4, green: 0.8, blue: 0.2) : score.value >= 40 ? .yellow : .red
        case .letterboxd: Color(red: 0.0, green: 0.88, blue: 0.33)
        case .allocinePress, .allocineAudience: Color(red: 1.0, green: 0.8, blue: 0.0)
        case .trakt: Color(red: 0.93, green: 0.11, blue: 0.14)
        }
    }
}

// MARK: - Info panel (Wikipedia-style infobox)

struct InfoPanel: View {
    let item: CinemaItem
    let facts: SeerrFacts?
    let details: CinemaDetails
    @Environment(CinemaState.self) private var cinema

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RemoteImage(item.posters, pixelWidth: 500) { PosterFallback(item: item) }
                .aspectRatio(2/3, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 12))
                .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
            Text(item.title).font(Cinema.headline(20)).foregroundStyle(Cinema.paper)
            if let o = facts?.originalTitle, o != item.title { row("Original title", o) }
            people(item.kind == .movie ? "Directed by" : "Created by", item.kind == .movie ? facts?.directors ?? [] : facts?.createdBy ?? [])
            people("Written by", Array((facts?.writers ?? []).prefix(4)))
            people("Starring", Array(details.cast.prefix(5)).map { SeerrCrew(id: $0.id, name: $0.name, job: "", department: "", profilePath: $0.profilePath) })
            people("Music by", facts?.composers ?? [])
            people("Cinematography", facts?.photography ?? [])
            if let d = facts?.releaseDate.flatMap(Self.date) { row(item.kind == .movie ? "Release date" : "First aired", d) }
            if item.kind == .show, let l = facts?.lastAirDate.flatMap(Self.date) { row("Last aired", l) }
            if let s = facts?.seasons { row("Seasons", "\(s)" + (facts?.episodes.map { " · \($0) episodes" } ?? "")) }
            if let r = facts?.runtime ?? item.runtime, r > 0 { row(item.kind == .movie ? "Running time" : "Episode length", "\(r) minutes") }
            if let n = facts?.networks, !n.isEmpty { row("Network", n.joined(separator: ", ")) }
            if let c = facts?.companies, !c.isEmpty { row("Production", c.prefix(3).joined(separator: ", ")) }
            if let c = facts?.countries, !c.isEmpty { row("Country", c.joined(separator: ", ")) }
            if let l = facts?.spokenLanguages, !l.isEmpty { row("Language", l.prefix(3).joined(separator: ", ")) }
            if let b = facts?.budget { row("Budget", Self.money(b)) }
            if let r = facts?.revenue { row("Box office", Self.money(r)) }
            if let s = facts?.status { row("Status", s) }
            if let c = item.certification, !c.isEmpty { row("Rated", c) }
            if let k = facts?.keywords, !k.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Themes").font(.system(size: 11, weight: .semibold)).foregroundStyle(Cinema.faint)
                    FlowLayout(spacing: 5) {
                        ForEach(k.prefix(10), id: \.self) { Text($0).font(.system(size: 11)).foregroundStyle(Cinema.mist)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(.white.opacity(0.07), in: .capsule) }
                    }
                }
            }
            if let h = facts?.homepage, let u = URL(string: h) {
                Link(destination: u) { Label("Official website", systemImage: "safari").font(.system(size: 12, weight: .medium)) }
                    .foregroundStyle(Cinema.ember)
            }
        }
        .padding(18)
        .background(.white.opacity(0.045), in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.08)))
    }

    private func row(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.system(size: 11, weight: .semibold)).foregroundStyle(Cinema.faint)
            Text(v).font(.system(size: 13)).foregroundStyle(Cinema.paper.opacity(0.92)).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func people(_ k: String, _ list: [SeerrCrew]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(k).font(.system(size: 11, weight: .semibold)).foregroundStyle(Cinema.faint)
                FlowLayout(spacing: 4) {
                    ForEach(list) { p in
                        Button { cinema.path.append(PersonRef(id: p.id, name: p.name, profilePath: p.profilePath, role: p.job)) } label: {
                            Text(p.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Cinema.paper)
                                .underline(color: Cinema.paper.opacity(0.25))
                        }
                        .buttonStyle(.plain)
                        .help("See \(p.name)'s work")
                    }
                }
            }
        }
    }

    static func date(_ s: String) -> String? {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)?.formatted(date: .long, time: .omitted)
    }
    static func money(_ v: Int) -> String {
        v >= 1_000_000 ? "$" + String(format: "%.0f", Double(v) / 1_000_000) + " million" : "$" + v.formatted()
    }
}

// MARK: - Person page

struct CinemaPersonView: View {
    let ref: PersonRef
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var person: SeerrPerson?
    @State private var credits: [SeerrCredit] = []
    @State private var genres: [Int: String] = [:]
    @State private var dept = "All"
    @State private var bioExpanded = false
    @AppStorage("cinema.filmographyList") private var asList = false
    @State private var appeared = false

    private var library: [CinemaItem] { CinemaCatalog.movies(app) + CinemaCatalog.shows(app) }
    private func owned(_ c: SeerrCredit) -> CinemaItem? {
        library.first { $0.tmdbID == c.tmdbID && ($0.kind == .movie) == c.isMovie }
    }
    private func item(_ c: SeerrCredit) -> CinemaItem {
        if let o = owned(c) { return o }
        return CinemaItem(id: "d\(c.isMovie ? "m" : "t")\(c.tmdbID)", kind: c.isMovie ? .movie : .show, title: c.title, year: c.year,
                          overview: c.overview, rating: c.voteAverage, posters: [TMDB.image(c.posterPath, "w500")],
                          backdrops: [TMDB.image(c.backdropPath, "w1280")], tmdbID: c.tmdbID, available: false, source: .discover)
    }

    /// Credits ranked for you: quality (score, weighted by votes) plus affinity with the genres you collect.
    private var picks: [SeerrCredit] {
        var affinity: [String: Double] = [:]
        let lib = library.filter(\.available)
        for i in lib { for g in i.genres { affinity[g, default: 0] += 1 } }
        let maxA = affinity.values.max() ?? 1
        return credits.filter { owned($0) == nil && $0.posterPath != nil && ($0.voteCount ?? 0) > 50 }
            .map { c -> (SeerrCredit, Double) in
                let q = (c.voteAverage ?? 0) / 10 * min(1, log10(Double(c.voteCount ?? 1)) / 4)
                let a = c.genreIDs.compactMap { genres[$0] }.map { (affinity[$0] ?? 0) / maxA }.max() ?? 0
                return (c, q * 0.6 + a * 0.4)
            }
            .sorted { $0.1 > $1.1 }.prefix(12).map(\.0)
    }

    private var departments: [String] {
        ["All"] + Array(Set(credits.compactMap(\.department))).sorted { a, b in a == "Acting" ? true : b == "Acting" ? false : a < b }
    }
    private var filmography: [SeerrCredit] {
        credits.filter { dept == "All" || $0.department == dept }.sorted { ($0.date ?? "0") > ($1.date ?? "0") }
    }
    private var heroBackdrop: URL? {
        TMDB.image(credits.filter { $0.backdropPath != nil }.max { ($0.popularity ?? 0) < ($1.popularity ?? 0) }?.backdropPath, "w1280")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 46) {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage([heroBackdrop], pixelWidth: 1600) { Cinema.ink }
                        .frame(height: 440).clipped()
                        .blur(radius: 2)
                        .overlay(BackdropFade())
                    HStack(alignment: .bottom, spacing: 28) {
                        RemoteImage([TMDB.image(person?.profilePath ?? ref.profilePath, "h632")], pixelWidth: 500) {
                            ZStack { Circle().fill(.white.opacity(0.08)); Text(String(ref.name.prefix(1))).font(Cinema.display(64)).foregroundStyle(Cinema.mist) }
                        }
                        .frame(width: 190, height: 190).clipShape(.circle)
                        .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 2))
                        .shadow(color: .black.opacity(0.6), radius: 24, y: 12)
                        .scaleEffect(appeared ? 1 : 0.7).opacity(appeared ? 1 : 0)
                        VStack(alignment: .leading, spacing: 8) {
                            Text((person?.knownFor ?? ref.role ?? "").uppercased()).font(Cinema.eyebrow).tracking(3).foregroundStyle(Cinema.ember)
                            Text(ref.name).font(Cinema.display(58)).foregroundStyle(Cinema.paper)
                            HStack(spacing: 14) {
                                if let b = person?.birthday.flatMap(InfoPanel.date) {
                                    Label(b + (age.map { " (\($0))" } ?? ""), systemImage: "gift").labelStyle(.titleAndIcon)
                                }
                                if let d = person?.deathday.flatMap(InfoPanel.date) { Label(d, systemImage: "leaf") }
                                if let p = person?.placeOfBirth { Label(p, systemImage: "mappin.and.ellipse") }
                            }
                            .font(Cinema.meta).foregroundStyle(Cinema.mist)
                            Text("\(credits.count) titles · \(credits.filter { owned($0) != nil }.count) in your library")
                                .font(Cinema.meta).foregroundStyle(Cinema.faint)
                        }
                        .offset(y: appeared ? 0 : 20).opacity(appeared ? 1 : 0)
                    }
                    .padding(.leading, 64).padding(.bottom, 30)
                }
                if let bio = person?.biography {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(bio).font(.system(size: 15)).lineSpacing(4).foregroundStyle(Cinema.paper.opacity(0.85))
                            .lineLimit(bioExpanded ? nil : 4).frame(maxWidth: 760, alignment: .leading)
                        Button(bioExpanded ? "Show less" : "Read more") { withAnimation(Cinema.glide) { bioExpanded.toggle() } }
                            .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.ember)
                    }
                    .padding(.horizontal, 64)
                }
                let mine = credits.compactMap(owned)
                if !mine.isEmpty {
                    Shelf(title: "In Your Library") { ForEach(uniqued(mine)) { CinemaPoster(item: $0, width: 150) } }
                }
                if !picks.isEmpty {
                    Shelf(title: "Picked for You", subtitle: "Their best work that matches what you watch") {
                        ForEach(picks) { CinemaPoster(item: item($0), width: 150) }
                    }
                }
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 18) {
                        Text("Filmography").font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                        ForEach(departments, id: \.self) { d in
                            Button { withAnimation(Cinema.glide) { dept = d } } label: {
                                Text(d).font(.system(size: 13, weight: dept == d ? .bold : .medium)).foregroundStyle(dept == d ? Cinema.paper : Cinema.faint)
                            }
                            .buttonStyle(.plain)
                        }
                    Spacer()
                    Picker("", selection: $asList) { Image(systemName: "timeline.selection").tag(false); Image(systemName: "list.bullet").tag(true) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("Timeline or list")
                    }
                    if asList {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(filmography) { c in FilmographyRow(credit: c, owned: owned(c) != nil) { cinema.open(item(c)) } }
                        }
                    }
                }
                .padding(.horizontal, 64)
                if !asList && !filmography.isEmpty {
                    FilmographyTimeline(credits: filmography, owned: { owned($0) != nil }) { cinema.open(item($0)) }
                }
            }
            .padding(.bottom, 90)
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .task {
            withAnimation(Cinema.reveal.delay(0.1)) { appeared = true }
            guard let seerr = app.seerr?.client else { return }
            async let p = try? seerr.person(id: ref.id)
            async let c = try? seerr.personCredits(id: ref.id)
            async let gm = try? seerr.genreNames(isMovie: true)
            async let gt = try? seerr.genreNames(isMovie: false)
            let (pp, cc, g1, g2) = await (p, c, gm, gt)
            person = pp
            genres = (g1 ?? [:]).merging(g2 ?? [:]) { a, _ in a }
            withAnimation(Cinema.reveal) { credits = cc ?? [] }
        }
    }

    private var age: Int? {
        guard let b = person?.birthday, let y = Int(b.prefix(4)) else { return nil }
        let end = person?.deathday.flatMap { Int($0.prefix(4)) } ?? Calendar.current.component(.year, from: .now)
        return end - y
    }

    private func uniqued(_ items: [CinemaItem]) -> [CinemaItem] {
        var seen = Set<String>(); return items.filter { seen.insert($0.id).inserted }
    }
}

private struct FilmographyRow: View {
    let credit: SeerrCredit
    let owned: Bool
    var open: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            HStack(spacing: 16) {
                Text(credit.year.map(String.init) ?? "—").font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Cinema.faint).frame(width: 44, alignment: .leading)
                RemoteImage([TMDB.image(credit.posterPath, "w92")], pixelWidth: 92) { Color.white.opacity(0.06) }
                    .frame(width: 34, height: 51).clipShape(.rect(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(credit.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper)
                        if owned { Image(systemName: "checkmark.circle.fill").foregroundStyle(Cinema.ember).help("In your library") }
                        if !credit.isMovie { Text("Series").font(.system(size: 10, weight: .bold)).foregroundStyle(Cinema.faint)
                            .padding(.horizontal, 6).padding(.vertical, 2).overlay(Capsule().strokeBorder(Cinema.faint)) }
                    }
                    if let r = credit.role, !r.isEmpty { Text(r).font(.system(size: 12)).foregroundStyle(Cinema.mist).lineLimit(1) }
                }
                Spacer()
                if let v = credit.voteAverage, v > 0 {
                    Label(String(format: "%.1f", v), systemImage: "star.fill").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Cinema.ember.opacity(0.85))
                }
            }
            .padding(.vertical, 6).padding(.horizontal, 10)
            .background(.white.opacity(hover ? 0.06 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}


/// The compiled score: a big ring and a verdict.
struct CompositeScore: View {
    let score: Int
    let sources: Int
    var large = false
    @State private var shown = false
    private var color: Color {
        score >= 75 ? Color(red: 0.3, green: 0.85, blue: 0.45) : score >= 55 ? Color(red: 1, green: 0.75, blue: 0.2) : Color(red: 1, green: 0.42, blue: 0.35)
    }
    var body: some View {
        HStack(spacing: large ? 14 : 8) {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: large ? 6 : 3.5)
                Circle().trim(from: 0, to: shown ? Double(score) / 100 : 0)
                    .stroke(color, style: StrokeStyle(lineWidth: large ? 6 : 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(score)").font(.system(size: large ? 26 : 13, weight: .heavy).monospacedDigit()).foregroundStyle(Cinema.paper)
                    .contentTransition(.numericText(value: Double(score)))
            }
            .frame(width: large ? 72 : 34, height: large ? 72 : 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(CinemaDetails.verdict(score)).font(.system(size: large ? 20 : 13, weight: .bold)).foregroundStyle(Cinema.paper)
                Text("Score from \(sources) source\(sources == 1 ? "" : "s")").font(.system(size: large ? 12 : 10, weight: .medium)).foregroundStyle(Cinema.faint)
            }
        }
        .help("Compiled from every rating Pilothouse found for this title, normalized to 100")
        .onAppear { withAnimation(.spring(response: 1.0, dampingFraction: 0.8).delay(0.2)) { shown = true } }
    }
}


/// A person's career as a horizontal, zoomable timeline: one poster per title, placed at its release date,
/// alternating above and below the axis; hover to read, click to open, pinch or ± to zoom.
struct FilmographyTimeline: View {
    let credits: [SeerrCredit]
    let owned: (SeerrCredit) -> Bool
    let open: (SeerrCredit) -> Void
    @State private var yearWidth: CGFloat = 92
    @State private var zoomStart: CGFloat?
    @State private var hovered: String?
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cardW: CGFloat = 64, cardH: CGFloat = 96, laneStep: CGFloat = 104

    private struct Placed: Identifiable { let credit: SeerrCredit; let x: CGFloat; let above: Bool; let lane: Int; var id: String { credit.id } }

    private var dated: [SeerrCredit] {
        credits.filter { $0.year != nil }.sorted { ($0.date ?? "") < ($1.date ?? "") }
    }
    private var range: (Int, Int) {
        let ys = dated.compactMap(\.year)
        return ((ys.min() ?? 2000) - 1, (ys.max() ?? 2000) + 1)
    }

    private func x(_ c: SeerrCredit) -> CGFloat {
        guard let d = c.date, d.count >= 7, let y = Int(d.prefix(4)) else { return CGFloat((c.year ?? range.0) - range.0) * yearWidth }
        let m = Int(d.dropFirst(5).prefix(2)) ?? 6
        return (CGFloat(y - range.0) + CGFloat(m - 1) / 12) * yearWidth
    }

    /// Greedy lanes: alternate sides, take the first free lane at this x; add lanes only when a busy year needs them.
    private var layout: (items: [Placed], lanes: Int) {
        for lanes in 1...8 {
            var free: [[CGFloat]] = [Array(repeating: -.infinity, count: lanes), Array(repeating: -.infinity, count: lanes)]
            var out: [Placed] = []
            var side = 0
            var fits = true
            for c in dated {
                let px = x(c)
                var chosen: (Int, Int)?
                for attempt in 0..<2 {
                    let sd = (side + attempt) % 2
                    if let l = free[sd].firstIndex(where: { $0 + cardW + 8 <= px }) { chosen = (sd, l); break }
                }
                guard let (sd, l) = chosen else { fits = false; break }
                free[sd][l] = px
                out.append(Placed(credit: c, x: px, above: sd == 0, lane: l))
                side = 1 - side
            }
            if fits || lanes == 8 {
                if fits { return (out, lanes) }
            }
        }
        // Still too dense at this zoom: overlap gracefully on the last lane.
        var out: [Placed] = []
        var side = 0, i = 0
        for c in dated { out.append(Placed(credit: c, x: x(c), above: side == 0, lane: i % 8)); side = 1 - side; i += 1 }
        return (out, 8)
    }

    var body: some View {
        let l = layout
        let items = l.items
        let width = CGFloat(range.1 - range.0 + 1) * yearWidth + 128
        let half = CGFloat(l.lanes - 1) * laneStep + cardH / 2 + 60
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(dated.count) titles · \(range.0 + 1)–\(range.1 - 1)").font(.system(size: 12)).foregroundStyle(Cinema.faint)
                Spacer()
                Button { withAnimation(Cinema.glide) { yearWidth = max(36, yearWidth / 1.4) } } label: { Image(systemName: "minus.magnifyingglass") }
                    .buttonStyle(CinemaIconButton(size: 30)).help("Zoom out").accessibilityLabel("Zoom out")
                Button { withAnimation(Cinema.glide) { yearWidth = min(260, yearWidth * 1.4) } } label: { Image(systemName: "plus.magnifyingglass") }
                    .buttonStyle(CinemaIconButton(size: 30)).help("Zoom in").accessibilityLabel("Zoom in")
            }
            .padding(.horizontal, 64)
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    // Axis with year ticks; decades are labelled larger.
                    Rectangle().fill(LinearGradient(colors: [.clear, Cinema.paper.opacity(0.35), Cinema.paper.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing))
                        .frame(width: width, height: 2).offset(y: half)
                    ForEach(range.0...range.1, id: \.self) { y in
                        let decade = y % 10 == 0
                        if decade || yearWidth >= 60 || y % 5 == 0 {
                            VStack(spacing: 3) {
                                Rectangle().fill(Cinema.paper.opacity(decade ? 0.6 : 0.25)).frame(width: 1, height: decade ? 14 : 8)
                                Text(String(y)).font(.system(size: decade ? 13 : 10, weight: decade ? .bold : .medium).monospacedDigit())
                                    .foregroundStyle(decade ? Cinema.paper : Cinema.faint)
                            }
                            .fixedSize()
                            .position(x: CGFloat(y - range.0) * yearWidth + 64, y: half + 18)
                        }
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, p in
                        let dy = (CGFloat(p.lane) * laneStep + cardH / 2 + 30) * (p.above ? -1 : 1)
                        let isHover = hovered == p.id
                        // Connector to the axis.
                        Rectangle().fill((owned(p.credit) ? Cinema.ember : Cinema.paper).opacity(isHover ? 0.9 : 0.25))
                            .frame(width: 1, height: abs(dy) - cardH / 2)
                            .position(x: p.x + 64, y: half + dy / 2 + (p.above ? cardH / 4 : -cardH / 4))
                        Circle().fill(owned(p.credit) ? Cinema.ember : Cinema.paper.opacity(0.6)).frame(width: isHover ? 10 : 6, height: isHover ? 10 : 6)
                            .position(x: p.x + 64, y: half + 1)
                        TimelineCard(credit: p.credit, owned: owned(p.credit), hovered: isHover, width: cardW, height: cardH)
                            .position(x: p.x + 64, y: half + dy)
                            .zIndex(isHover ? 100 : Double(i) * 0.001)
                            .onHover { h in withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { hovered = h ? p.id : (hovered == p.id ? nil : hovered) } }
                            .onTapGesture { open(p.credit) }
                            .opacity(shown ? 1 : 0)
                            .scaleEffect(shown ? 1 : 0.6)
                            .animation(reduceMotion ? nil : Cinema.reveal.delay(Double(i % 30) * 0.02), value: shown)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(p.credit.title), \(p.credit.year.map(String.init) ?? ""), \(p.credit.role ?? "")\(owned(p.credit) ? ", in your library" : "")")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { open(p.credit) }
                    }
                }
                .frame(width: width, height: half * 2 + 10, alignment: .topLeading)
                .contentShape(.rect)
                .gesture(MagnifyGesture()
                    .onChanged { v in
                        if zoomStart == nil { zoomStart = yearWidth }
                        yearWidth = min(260, max(36, zoomStart! * v.magnification))
                    }
                    .onEnded { _ in zoomStart = nil })
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)          // start at their latest work
        }
        .onAppear { shown = true }
    }
}

private struct TimelineCard: View {
    let credit: SeerrCredit
    let owned: Bool
    let hovered: Bool
    let width: CGFloat
    let height: CGFloat
    var body: some View {
        ZStack(alignment: .top) {
            RemoteImage([TMDB.image(credit.posterPath, "w185")], pixelWidth: 185) {
                ZStack { Rectangle().fill(.white.opacity(0.07)); Text(credit.title).font(.system(size: 9, weight: .semibold)).foregroundStyle(Cinema.mist).padding(4) }
            }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(owned ? Cinema.ember : .white.opacity(hovered ? 0.5 : 0.1), lineWidth: owned ? 2 : 1))
            .shadow(color: .black.opacity(hovered ? 0.6 : 0.3), radius: hovered ? 16 : 5, y: hovered ? 8 : 3)
            if hovered {
                VStack(alignment: .leading, spacing: 2) {
                    Text(credit.title).font(.system(size: 12, weight: .bold)).foregroundStyle(Cinema.paper).lineLimit(2)
                    if let r = credit.role, !r.isEmpty { Text(r).font(.system(size: 11)).foregroundStyle(Cinema.mist).lineLimit(2) }
                    HStack(spacing: 6) {
                        if let y = credit.year { Text(String(y)) }
                        if let v = credit.voteAverage, v > 0 { Label(String(format: "%.1f", v), systemImage: "star.fill") }
                        if owned { Label("Yours", systemImage: "checkmark.circle.fill").foregroundStyle(Cinema.ember) }
                    }
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Cinema.faint)
                }
                .padding(8)
                .frame(width: 170, alignment: .leading)
                .background(.black.opacity(0.85), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.12)))
                .offset(y: height + 6)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .scaleEffect(hovered ? 1.3 : 1)
    }
}

#if DEBUG
/// PILOTHOUSE_DEMO_TIMELINE=1: the timeline with the library's movies (no request service needed).
struct TimelinePreviewOverlay: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let credits: [SeerrCredit] = app.allRadarr.flatMap(\.movies).compactMap { m in
            guard let poster = m.images?.image("poster")?.remoteUrl ?? m.remotePoster, let r = poster.range(of: "/t/p/") else { return nil }
            let path = "/" + poster[r.upperBound...].split(separator: "/", maxSplits: 1).last.map(String.init)!
            let date = m.inCinemas.map { $0.formatted(.iso8601.year().month().day()) } ?? "\(m.year)-06-01"
            return SeerrCredit.preview(id: m.tmdbId, title: m.title, date: date, poster: path, rating: m.ratings?.tmdb?.value ?? 0)
        }
        ZStack {
            Cinema.ink
            FilmographyTimeline(credits: credits, owned: { $0.tmdbID % 3 == 0 }) { _ in }.id(credits.count)
        }
        .ignoresSafeArea()
        .task { await CinemaLoader.refresh(app) }
    }
}
#endif
