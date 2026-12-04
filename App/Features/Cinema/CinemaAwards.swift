import SwiftUI
import PilothouseKit
import PilothouseUI

// Awards won and nominations for a title (and those its people received for it), from Wikidata.
// Library: a hero badge and an "Awards" section. Manage: a compact card.

private let gold = Color(red: 0.96, green: 0.79, blue: 0.40)

extension TitleAwards {
    /// "Won 4 Oscars · 16 wins · 6 nominations".
    var headline: String {
        var parts: [String] = []
        let oscars = oscarWins
        if oscars > 0 { parts.append(oscars == 1 ? String(localized: "Won 1 Oscar") : String(localized: "Won \(oscars) Oscars")) }
        let w = wins.count, n = nominations.count
        if w > 0 { parts.append(w == 1 ? String(localized: "1 win") : String(localized: "\(w) wins")) }
        if n > 0 { parts.append(n == 1 ? String(localized: "1 nomination") : String(localized: "\(n) nominations")) }
        return parts.joined(separator: " · ")
    }

    /// A short claim for the hero, only when it is notable: "4 Oscars", "Palme d'Or", "Golden Globes winner".
    var badge: String? {
        if oscarWins > 0 { return oscarWins == 1 ? String(localized: "Oscar winner") : String(localized: "\(oscarWins) Oscars") }
        if wins(in: "cannes") > 0, let palme = wins.first(where: { $0.groupKey == "cannes" && $0.awardID == "Q179808" }) { return palme.award }
        if let top = topWin, top.rank <= 5 { return String(localized: "\(top.group) winner") }
        if oscarNominations > 0 {
            return oscarNominations == 1 ? String(localized: "Oscar nominee") : String(localized: "\(oscarNominations) Oscar nominations")
        }
        if Set(wins.map(\.awardID)).count >= 5 { return String(localized: "Award winner") }
        return nil
    }
}

/// Loads a title's awards once per title (the service dedupes and caches them).
private struct AwardsLoader: ViewModifier {
    let imdb: String?
    let tmdb: Int?
    let isMovie: Bool
    @Binding var awards: TitleAwards?
    func body(content: Content) -> some View {
        // The task hangs off a view that always exists: the content is empty until the awards arrive,
        // and an empty view never runs its tasks.
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .task(id: "\(imdb ?? "")|\(tmdb ?? 0)|\(isMovie)") {
                    let a = await TitleAwardsService.shared.awards(imdb: imdb, tmdb: tmdb, isMovie: isMovie)
                    withAnimation(Cinema.reveal) { awards = a }
                }
                .accessibilityHidden(true)
            content
        }
    }
}

extension View {
    fileprivate func loadAwards(imdb: String?, tmdb: Int?, isMovie: Bool, into awards: Binding<TitleAwards?>) -> some View {
        modifier(AwardsLoader(imdb: imdb, tmdb: tmdb, isMovie: isMovie, awards: awards))
    }
    fileprivate func loadAwards(_ item: CinemaItem, into awards: Binding<TitleAwards?>) -> some View {
        loadAwards(imdb: item.imdbID, tmdb: item.tmdbID, isMovie: item.kind == .movie, into: awards)
    }
}

// MARK: - Library: hero badge

/// A laurel next to the score in the hero: "❦ 4 Oscars ❦". Nothing when the title has no notable wins.
struct CinemaAwardsBadge: View {
    let item: CinemaItem
    @State private var awards: TitleAwards?

    var body: some View {
        Group {
            if let awards, let text = awards.badge {
                HStack(spacing: 3) {
                    Image(systemName: "laurel.leading")
                    Text(text).font(.system(size: 13, weight: .semibold, design: .serif)).lineLimit(1)
                    Image(systemName: "laurel.trailing")
                }
                .foregroundStyle(gold)
                .help(awards.headline)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .loadAwards(item, into: $awards)
    }
}

// MARK: - Library: section

/// "Awards": a headline, then one card per ceremony family (Oscars first), wins bright and nominations dim.
struct CinemaAwardsSection: View {
    let item: CinemaItem
    @State private var awards: TitleAwards?

    var body: some View {
        Group {
            if let awards, !awards.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text("Awards").font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                        Text(awards.headline).font(Cinema.meta).foregroundStyle(Cinema.mist)
                    }
                    .padding(.horizontal, 64)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 18) {
                            ForEach(awards.groups) { AwardGroupCard(group: $0) }
                        }
                        .padding(.horizontal, 64)
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.hidden)
                }
                .transition(.opacity)
            }
        }
        .loadAwards(item, into: $awards)
    }
}

/// One ceremony family: laurels around the number of wins, then each award with its year and people.
private struct AwardGroupCard: View {
    let group: TitleAwards.Group
    @State private var expanded = false
    private let limit = 6

    private var entries: [AwardEntry] { group.wins + group.nominations }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if !group.wins.isEmpty {
                    HStack(spacing: 2) {
                        Image(systemName: "laurel.leading")
                        Text("\(Set(group.wins.map(\.awardID)).count)").font(Cinema.display(26)).monospacedDigit()
                        Image(systemName: "laurel.trailing")
                    }
                    .font(.system(size: 22))
                    .foregroundStyle(gold)
                } else {
                    Image(systemName: "rosette").font(.system(size: 22)).foregroundStyle(Cinema.faint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.name).font(Cinema.headline(17)).foregroundStyle(Cinema.paper).lineLimit(2)
                    Text(summary).font(.system(size: 11, weight: .medium)).foregroundStyle(Cinema.faint)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(expanded ? entries : Array(entries.prefix(limit))) { AwardRow(entry: $0) }
            }
            if entries.count > limit {
                Button { withAnimation(Cinema.glide) { expanded.toggle() } } label: {
                    Text(expanded ? "Show less" : "\(entries.count - limit) more")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Cinema.ember)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .frame(width: 320, alignment: .topLeading)
        .background(.white.opacity(group.wins.isEmpty ? 0.035 : 0.06), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(group.wins.isEmpty ? .white.opacity(0.08) : gold.opacity(0.22)))
    }

    private var summary: String {
        let w = group.wins.count, n = group.nominations.count
        var parts: [String] = []
        if w > 0 { parts.append(w == 1 ? String(localized: "1 win") : String(localized: "\(w) wins")) }
        if n > 0 { parts.append(n == 1 ? String(localized: "1 nomination") : String(localized: "\(n) nominations")) }
        return parts.joined(separator: " · ")
    }
}

/// "🏆 Best Director · 2020 — Bong Joon-ho". People with a known TMDB id open their page.
private struct AwardRow: View {
    let entry: AwardEntry
    @Environment(CinemaState.self) private var cinema

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: entry.won ? "trophy.fill" : "circle")
                .font(.system(size: entry.won ? 11 : 7, weight: .semibold))
                .foregroundStyle(entry.won ? gold : Cinema.faint)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.category)
                        .font(.system(size: 13, weight: entry.won ? .semibold : .regular))
                        .foregroundStyle(entry.won ? Cinema.paper : Cinema.mist)
                        .lineLimit(2)
                    if let y = entry.year { Text(String(y)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Cinema.faint) }
                }
                if !entry.people.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(Array(entry.people.prefix(3).enumerated()), id: \.element.wikidataID) { i, p in
                            if i > 0 { Text(", ").foregroundStyle(Cinema.faint) }
                            person(p)
                        }
                        if entry.people.count > 3 { Text(" +\(entry.people.count - 3)").foregroundStyle(Cinema.faint) }
                    }
                    .font(.system(size: 12))
                    .lineLimit(1)
                }
            }
        }
        .opacity(entry.won ? 1 : 0.8)
        .help(entry.ceremony.map { "\(entry.award) — \($0)" } ?? entry.award)
    }

    @ViewBuilder
    private func person(_ p: AwardPerson) -> some View {
        if let id = p.tmdbID {
            Button { cinema.path.append(PersonRef(id: id, name: p.name)) } label: {
                Text(p.name).foregroundStyle(entry.won ? Cinema.ember : Cinema.ember.opacity(0.7))
            }
            .buttonStyle(.plain)
            .help("See \(p.name)'s movies and shows")
        } else {
            Text(p.name).foregroundStyle(Cinema.mist)
        }
    }
}

// MARK: - Manage: compact card

/// The same data for Manage mode's movie and series pages: a headline and the wins by family.
struct AwardsCard: View {
    let imdb: String?
    let tmdb: Int?
    let isMovie: Bool
    @State private var awards: TitleAwards?

    var body: some View {
        Group {
            if let awards, !awards.isEmpty {
                GlassCard(title: "Awards", symbol: "trophy", tint: .yellow) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(awards.headline).font(.callout.weight(.semibold))
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            ForEach(awards.groups.prefix(8)) { g in
                                GridRow(alignment: .firstTextBaseline) {
                                    Text(g.name).foregroundStyle(.secondary)
                                    Text(line(g)).lineLimit(2).textSelection(.enabled)
                                }
                                .font(.callout)
                            }
                        }
                        if awards.groups.count > 8 {
                            Text("and \(awards.groups.count - 8) more").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .loadAwards(imdb: imdb, tmdb: tmdb, isMovie: isMovie, into: $awards)
    }

    /// "Won Best Picture (2020), Best Director (2020) · 2 nominations".
    private func line(_ g: TitleAwards.Group) -> String {
        var seen = Set<String>()
        let won = g.wins.filter { seen.insert($0.awardID).inserted }
            .map { e in e.year.map { "\(e.category) (\($0))" } ?? e.category }
        var parts: [String] = []
        if !won.isEmpty { parts.append(String(localized: "Won \(won.joined(separator: ", "))")) }
        let n = g.nominations.count
        if n > 0 { parts.append(n == 1 ? String(localized: "1 nomination") : String(localized: "\(n) nominations")) }
        return parts.joined(separator: " · ")
    }
}
