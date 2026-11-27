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
                    }
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filmography) { c in FilmographyRow(credit: c, owned: owned(c) != nil) { cinema.open(item(c)) } }
                    }
                }
                .padding(.horizontal, 64)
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
