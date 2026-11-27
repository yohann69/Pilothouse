import SwiftUI
import PilothouseKit
import PilothouseUI

/// Navigation value for the watch-history page (pushed from My List).
struct HistoryRoute: Hashable {}

/// One play, tagged with the server it happened on.
struct WatchedEntry: Identifiable, Hashable {
    let entry: MSHistoryEntry
    let server: UUID
    var id: String { "\(server)|\(entry.id)" }
    var item: MSItem { entry.item }
    var date: Date { entry.viewedAt }
    var duration: TimeInterval { item.duration ?? item.media.first?.duration ?? 0 }
}

/// The signed-in user's plays across every connected media server (movies and episodes), newest first.
@Observable @MainActor
final class WatchHistory {
    private(set) var entries: [WatchedEntry] = []
    private(set) var failures: [String] = []
    private(set) var loaded = false

    func load(_ app: AppModel, limit: Int = 500) async {
        let servers = app.allMediaServers
        var all: [WatchedEntry] = [], errors: [String] = []
        await withTaskGroup(of: (UUID, String, Result<[MSHistoryEntry], Error>).self) { g in
            for s in servers {
                let provider = s.provider, id = s.config.id, name = s.name
                g.addTask {
                    do { return (id, name, .success(try await provider.history(limit: limit))) } catch { return (id, name, .failure(error)) }
                }
            }
            for await (id, name, r) in g {
                switch r {
                case .success(let list):
                    all += list.filter { $0.item.kind == .movie || $0.item.kind == .episode || $0.item.kind == .video }
                        .map { WatchedEntry(entry: $0, server: id) }
                case .failure(let e): errors.append("\(name): \(e.localizedDescription)")
                }
            }
        }
        withAnimation(Cinema.reveal) {
            entries = all.sorted { $0.date > $1.date }
            failures = errors
            loaded = true
        }
    }
}

/// History grouped for display: days, and inside a day one row per movie or per show (its episodes together).
enum HistoryGrouping {
    struct Row: Identifiable {
        let id: String
        let entries: [WatchedEntry]       // newest first; several for a show
        var first: WatchedEntry { entries[0] }
        var isShow: Bool { first.item.kind == .episode }
    }
    struct Day: Identifiable {
        let id: Date
        let rows: [Row]
    }

    static func days(_ entries: [WatchedEntry], calendar: Calendar = .current) -> [Day] {
        var order: [Date] = []
        var byDay: [Date: [WatchedEntry]] = [:]
        for e in entries {
            let d = calendar.startOfDay(for: e.date)
            if byDay[d] == nil { order.append(d) }
            byDay[d, default: []].append(e)
        }
        return order.map { day in
            var rows: [Row] = [], showIndex: [String: Int] = [:]
            for e in byDay[day] ?? [] {
                if e.item.kind == .episode {
                    let key = "\(e.server)|\(e.item.grandparentID ?? e.item.grandparentTitle ?? e.item.id)"
                    if let i = showIndex[key] { rows[i] = Row(id: rows[i].id, entries: rows[i].entries + [e]) }
                    else { showIndex[key] = rows.count; rows.append(Row(id: "\(day.timeIntervalSince1970)|\(key)", entries: [e])) }
                } else {
                    rows.append(Row(id: e.id, entries: [e]))
                }
            }
            return Day(id: day, rows: rows)
        }
    }

    static func title(for day: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        let sameYear = calendar.isDate(day, equalTo: .now, toGranularity: .year)
        return sameYear ? day.formatted(.dateTime.weekday(.wide).day().month(.wide))
                        : day.formatted(.dateTime.day().month(.wide).year())
    }
}

/// Light personal stats computed from history (LIB-S2).
struct WatchStats {
    var monthHours: Double = 0
    var monthPlays = 0
    var topGenres: [(String, Int)] = []
    var topShow: (title: String, episodes: Int)?
    /// Minutes watched per day for the last 12 weeks, oldest first (84 values, ending today).
    var daily: [Double] = []

    init(_ entries: [WatchedEntry], genres: (WatchedEntry) -> [String], now: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -83, to: today) else { return }
        var minutes = [Double](repeating: 0, count: 84)
        var genreCount: [String: Int] = [:], shows: [String: Int] = [:]
        for e in entries {
            if calendar.isDate(e.date, equalTo: now, toGranularity: .month) {
                monthHours += e.duration / 3600
                monthPlays += 1
            }
            let d = calendar.startOfDay(for: e.date)
            guard d >= start else { continue }
            if let i = calendar.dateComponents([.day], from: start, to: d).day, minutes.indices.contains(i) { minutes[i] += e.duration / 60 }
            for g in genres(e).prefix(3) { genreCount[g, default: 0] += 1 }
            if e.item.kind == .episode, let show = e.item.grandparentTitle { shows[show, default: 0] += 1 }
        }
        daily = minutes
        topGenres = genreCount.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map { ($0.key, $0.value) }
        topShow = shows.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { ($0.key, $0.value) }
    }
}

/// "History": what you watched, by day, with a few personal stats on top. Click a row to open the title.
struct CinemaHistory: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var history = WatchHistory()
    @State private var shown = false

    var body: some View {
        let days = HistoryGrouping.days(history.entries)
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                HStack(alignment: .firstTextBaseline) {
                    Text("History").font(Cinema.display(52)).foregroundStyle(Cinema.paper)
                    if !history.entries.isEmpty {
                        Text("\(history.entries.count)").font(Cinema.headline(22)).foregroundStyle(Cinema.faint)
                    }
                }
                if !history.entries.isEmpty {
                    StatsBand(stats: WatchStats(history.entries, genres: genres))
                }
                if !history.loaded {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Remembering what you watched…") }
                        .font(.system(size: 15)).foregroundStyle(Cinema.mist)
                } else if history.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Nothing watched yet.").font(Cinema.headline(22)).foregroundStyle(Cinema.mist)
                        Text("Movies and episodes you finish on your media servers show up here.").font(.system(size: 15)).foregroundStyle(Cinema.faint)
                    }
                }
                ForEach(history.failures, id: \.self) { f in
                    Label(f, systemImage: "exclamationmark.triangle").font(Cinema.meta).foregroundStyle(Cinema.faint)
                }
                ForEach(Array(days.enumerated()), id: \.element.id) { i, day in
                    VStack(alignment: .leading, spacing: 14) {
                        Text(HistoryGrouping.title(for: day.id)).font(Cinema.headline(24)).foregroundStyle(Cinema.paper)
                        ForEach(day.rows) { row in
                            HistoryRowView(row: row, target: target(for: row.first))
                        }
                    }
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 20)
                    .animation(Cinema.reveal.delay(min(Double(i), 8) * 0.04), value: shown)
                }
            }
            .padding(.horizontal, 64).padding(.top, 110).padding(.bottom, 80)
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 40 } action: { _, v in cinema.scrolled = v }
        .task {
            await history.load(app)
            shown = true
        }
    }

    // MARK: Mapping to library titles

    private var catalogMovies: [CinemaItem] { CinemaCatalog.movies(app) }
    private var catalogShows: [CinemaItem] { CinemaCatalog.shows(app) }

    private static func key(_ title: String) -> String { title.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The library title a play belongs to (the show for an episode). Falls back to the media server's own item.
    func target(for e: WatchedEntry) -> CinemaItem {
        let i = e.item
        let server = app.mediaServer(e.server)
        if i.kind == .episode {
            let title = i.grandparentTitle ?? i.title
            if let hit = catalogShows.first(where: { Self.key($0.title) == Self.key(title) }) { return hit }
            let showID = i.grandparentID ?? i.id
            var posters: [URL?] = [], backdrops: [URL?] = []
            if let server {
                posters = [server.image(i.grandparentThumb ?? i.thumb, width: 500, height: 750)]
                backdrops = [server.image(i.grandparentArt ?? i.art ?? i.thumb, width: 1920, height: 1080)]
            }
            return CinemaItem(id: "h\(e.server)\(showID)", kind: .show, title: title, genres: i.genres, posters: posters,
                              backdrops: backdrops, source: .media(MediaRoute(server: e.server, itemID: showID)))
        }
        if let hit = catalogMovies.first(where: { m in
            (i.ids.tmdb != nil && m.tmdbID == i.ids.tmdb) || (i.ids.imdb != nil && m.imdbID == i.ids.imdb)
        }) ?? catalogMovies.first(where: { Self.key($0.title) == Self.key(i.title) && ($0.year == nil || i.year == nil || $0.year == i.year) }) {
            return hit
        }
        return CinemaItem(id: "h\(e.server)\(i.id)", kind: .movie, title: i.title, year: i.year, overview: i.summary, genres: i.genres,
                          runtime: i.duration.map { Int($0 / 60) }, rating: i.audienceRating, certification: i.contentRating,
                          posters: server?.poster(i, width: 500) ?? [], backdrops: server?.backdrop(i) ?? [],
                          tmdbID: i.ids.tmdb, imdbID: i.ids.imdb, source: .media(MediaRoute(server: e.server, itemID: i.id)))
    }

    /// Genres of a play: the server's, else the library title's.
    func genres(_ e: WatchedEntry) -> [String] {
        if !e.item.genres.isEmpty { return e.item.genres }
        let title = e.item.kind == .episode ? (e.item.grandparentTitle ?? "") : e.item.title
        let pool = e.item.kind == .episode ? catalogShows : catalogMovies
        return pool.first { Self.key($0.title) == Self.key(title) }?.genres ?? []
    }
}

/// One movie, or one show with the episodes watched that day.
private struct HistoryRowView: View {
    let row: HistoryGrouping.Row
    let target: CinemaItem
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @State private var frame: CGRect = .zero

    var body: some View {
        let e = row.first
        let server = app.mediaServer(e.server)
        Button { cinema.open(target, from: frame, backdrop: true) } label: {
            HStack(alignment: .center, spacing: 20) {
                RemoteImage(stillURLs(e, server), pixelWidth: 560) { PosterFallback(item: target) }
                    .frame(width: 208, height: 117)
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08)))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("cinema")) } action: { frame = $0 }
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.isShow ? (e.item.grandparentTitle ?? target.title) : e.item.title)
                        .font(Cinema.headline(20)).foregroundStyle(Cinema.paper).lineLimit(1)
                    if row.isShow {
                        ForEach(row.entries.reversed()) { ep in
                            Text([ep.item.episodeCode, ep.item.title].compactMap { $0 }.joined(separator: "  ·  "))
                                .font(Cinema.meta).foregroundStyle(Cinema.mist).lineLimit(1)
                        }
                    } else {
                        Text(movieMeta(e)).font(Cinema.meta).foregroundStyle(Cinema.mist).lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(e.date.formatted(date: .omitted, time: .shortened)).font(Cinema.meta.monospacedDigit()).foregroundStyle(Cinema.faint)
                    if row.entries.count > 1 {
                        Text("\(row.entries.count) episodes").font(Cinema.eyebrow).foregroundStyle(Cinema.ember)
                    }
                }
            }
            .padding(10)
            .contentShape(.rect)
        }
        .buttonStyle(HistoryRowStyle())
    }

    private func stillURLs(_ e: WatchedEntry, _ server: MediaServerStore?) -> [URL?] {
        guard let server else { return target.backdrops + target.posters }
        if e.item.kind == .episode { return server.still(e.item) + target.backdrops }
        return target.backdrops + server.backdrop(e.item) + target.posters
    }

    private func movieMeta(_ e: WatchedEntry) -> String {
        var parts: [String] = []
        if let y = e.item.year ?? target.year { parts.append(String(y)) }
        if let g = (e.item.genres.first ?? target.genres.first) { parts.append(g) }
        if e.duration > 0 { let m = Int(e.duration / 60); parts.append(m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60))" : "\(m) min") }
        return parts.joined(separator: "  ·  ")
    }
}

private struct HistoryRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration) }
    private struct RowBody: View {
        let configuration: ButtonStyle.Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(.white.opacity(configuration.isPressed ? 0.1 : hover ? 0.06 : 0), in: .rect(cornerRadius: 14))
                .scaleEffect(configuration.isPressed ? 0.99 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: hover)
                .onHover { hover = $0 }
        }
    }
}

/// Personal stats: hours this month, favorite genres, most-watched show, and a 12-week activity strip.
private struct StatsBand: View {
    let stats: WatchStats

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 44) {
                figure(String(format: stats.monthHours >= 10 ? "%.0f" : "%.1f", stats.monthHours), "hours this month",
                       detail: stats.monthPlays > 0 ? String(localized: "\(stats.monthPlays) plays") : nil)
                if let show = stats.topShow {
                    figure(show.title, "most-watched show", detail: String(localized: "\(show.episodes) episodes in 12 weeks"), serifSize: 26)
                }
                if !stats.topGenres.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("YOUR GENRES").font(Cinema.eyebrow).foregroundStyle(Cinema.faint)
                        HStack(spacing: 8) {
                            ForEach(stats.topGenres, id: \.0) { g, _ in
                                Text(g).font(.system(size: 13, weight: .semibold)).foregroundStyle(Cinema.paper)
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(.white.opacity(0.1), in: .capsule)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("LAST 12 WEEKS").font(Cinema.eyebrow).foregroundStyle(Cinema.faint)
                HeatStrip(daily: stats.daily)
            }
        }
        .padding(26)
        .background(.white.opacity(0.05), in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.07)))
    }

    private func figure(_ value: String, _ label: LocalizedStringKey, detail: String?, serifSize: CGFloat = 44) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Cinema.eyebrow).textCase(.uppercase).foregroundStyle(Cinema.faint)
            Text(value).font(Cinema.display(serifSize)).foregroundStyle(Cinema.paper).lineLimit(1)
            if let detail { Text(detail).font(Cinema.meta).foregroundStyle(Cinema.mist) }
        }
    }
}

/// 12 columns (weeks) × 7 rows (days); warmer means more minutes watched that day.
struct HeatStrip: View {
    let daily: [Double]          // oldest first, ending today
    var cell: CGFloat = 13
    var gap: CGFloat = 4

    var body: some View {
        let peak = max(daily.max() ?? 0, 1)
        // Pad the front so the last column ends today and each row is a weekday.
        let pad = (7 - daily.count % 7) % 7
        let cells = [Double?](repeating: nil, count: pad) + daily.map { Optional($0) }
        let weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }
        HStack(alignment: .top, spacing: gap) {
            ForEach(weeks.indices, id: \.self) { w in
                VStack(spacing: gap) {
                    ForEach(weeks[w].indices, id: \.self) { d in
                        let v = weeks[w][d]
                        RoundedRectangle(cornerRadius: 3)
                            .fill(color(v, peak: peak))
                            .frame(width: cell, height: cell)
                            .help(v.map { $0 > 0 ? String(localized: "\(Int($0.rounded())) min") : String(localized: "Nothing watched") } ?? "")
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Viewing activity over the last 12 weeks")
    }

    private func color(_ v: Double?, peak: Double) -> Color {
        guard let v else { return .clear }
        guard v > 0 else { return .white.opacity(0.06) }
        return Cinema.ember.opacity(0.25 + 0.75 * min(1, v / peak))
    }
}
