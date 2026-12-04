import SwiftUI
import PilothouseKit

/// Size of the wall's cells at a zoom level, and where a cell sits in world coordinates.
struct WallMetrics: Equatable {
    var zoom: CGFloat
    var cardW: CGFloat { 150 * zoom }
    var cardH: CGFloat { cardW * 1.5 }
    var gap: CGFloat { 24 * zoom }
    var cellW: CGFloat { cardW + gap }
    var cellH: CGFloat { cardH + gap }

    /// Centre of a cell's card (odd rows are shifted half a cell, like bricks).
    func center(_ c: WallCell) -> CGPoint {
        CGPoint(x: CGFloat(c.col) * cellW + (c.row.isMultiple(of: 2) ? 0 : cellW / 2) + cardW / 2,
                y: CGFloat(c.row) * cellH + cardH / 2)
    }

    /// Cells covering a world rect, with a one-cell margin so tiles never pop in at the edge.
    func range(_ r: CGRect) -> WallRange {
        WallRange(r0: Int(floor(r.minY / cellH)) - 1, r1: Int(ceil(r.maxY / cellH)) + 1,
                  c0: Int(floor(r.minX / cellW)) - 1, c1: Int(ceil(r.maxX / cellW)) + 1)
    }
}

struct WallRange: Equatable {
    var r0, r1, c0, c1: Int
    var cells: [WallCell] {
        var out: [WallCell] = []
        out.reserveCapacity((r1 - r0 + 1) * (c1 - c0 + 1))
        for r in r0...r1 { for c in c0...c1 { out.append(WallCell(row: r, col: c)) } }
        return out
    }
}

/// Where the Explore camera is. Only the wall layer reads it, so panning re-renders that layer and nothing else.
/// A fling is a pure function of time (exponential decay) sampled by a `TimelineView`, not a stream of state writes.
@Observable @MainActor
final class ExploreViewport {
    var camera: CGPoint = .zero          // world offset of the window's top-left (at `zoom`)
    var zoom: CGFloat = ExploreViewport.defaultZoom
    /// Live pinch factor on top of `zoom`, applied as one scale on the layer and committed when the pinch ends.
    var pinch: CGFloat = 1
    var pointer: CGPoint?                // in window coordinates
    private(set) var glide: Glide?

    @ObservationIgnored var dragStart: CGPoint?
    @ObservationIgnored var zoomStart: CGFloat?
    /// Direction of travel, to grow the wall where you're heading.
    @ObservationIgnored private(set) var heading = CGVector(dx: 1, dy: 0)
    /// The wall's origin in the "cinema" coordinate space (for title flights).
    @ObservationIgnored var origin: CGPoint = .zero
    @ObservationIgnored private var glideEnd: Task<Void, Never>?

    static let defaultZoom: CGFloat = 0.85
    static let zoomRange: ClosedRange<CGFloat> = 0.5...1.6

    struct Glide: Equatable {
        var from: CGPoint
        var by: CGVector
        var start: Date
        var tau: Double
        var duration: Double { tau * 6 }
    }

    var metrics: WallMetrics { WallMetrics(zoom: zoom) }

    func position(at date: Date) -> CGPoint {
        guard let g = glide else { return camera }
        let t = max(0, date.timeIntervalSince(g.start))
        let k = t >= g.duration ? 1 : (1 - exp(-t / g.tau)) / (1 - exp(-6))
        return CGPoint(x: g.from.x + g.by.dx * k, y: g.from.y + g.by.dy * k)
    }

    func stop() {
        guard glide != nil else { return }
        camera = position(at: .now)
        glide = nil
        glideEnd?.cancel()
    }

    func move(to p: CGPoint) {
        stop()
        note(CGVector(dx: p.x - camera.x, dy: p.y - camera.y))
        camera = p
    }

    func pan(_ dx: CGFloat, _ dy: CGFloat) { move(to: CGPoint(x: camera.x + dx, y: camera.y + dy)) }

    /// Glides by `by`, fast at first then slowing down naturally.
    func fling(_ by: CGVector, tau: Double = 0.24) {
        stop()
        guard hypot(by.dx, by.dy) > 1 else { return }
        note(by)
        let g = Glide(from: camera, by: by, start: .now, tau: tau)
        glide = g
        glideEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(g.duration))
            guard !Task.isCancelled, let self, self.glide == g else { return }
            self.camera = CGPoint(x: g.from.x + g.by.dx, y: g.from.y + g.by.dy)
            self.glide = nil
        }
    }

    /// Makes the pinch permanent, keeping the middle of the window where it is.
    func commitPinch(_ size: CGSize) {
        guard pinch != 1 else { return }
        stop()
        let new = zoom * pinch, cx = size.width / 2, cy = size.height / 2
        camera = CGPoint(x: (camera.x + cx) * new / zoom - cx, y: (camera.y + cy) * new / zoom - cy)
        zoom = new
        pinch = 1
    }

    private func note(_ v: CGVector) {
        let len = hypot(v.dx, v.dy)
        guard len > 0.5 else { return }
        // Smoothed, so a wobble doesn't flip where we fetch.
        heading = CGVector(dx: heading.dx * 0.8 + v.dx / len * 0.2, dy: heading.dy * 0.8 + v.dy / len * 0.2)
    }
}

/// What the Explore wall shows, for the whole session (the wall view is rebuilt on every tab switch).
///
/// One `WallFeed` per mix gives each cell a title the first time it's revealed and never repeats one. The
/// library is queued up front; Seerr titles arrive in batches — the next discover pages (trending, popular,
/// upcoming; movies and series) plus recommendations and similar titles for what's at the leading edge of the
/// screen or was just looked at — whenever a feed runs low. Those "more like this" titles are tagged with the
/// title that inspired them and placed next to it.
@Observable @MainActor
final class ExploreFeedStore {
    static let shared = ExploreFeedStore()

    private(set) var revision = 0

    @ObservationIgnored var zoom = ExploreViewport.defaultZoom
    @ObservationIgnored private var feeds: [ExploreWall.Mix: WallFeed<String, CinemaItem>] = [:]
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var emptyRefills = 0
    @ObservationIgnored private var seeded: Set<String> = []
    @ObservationIgnored private var interest: [CinemaItem] = []
    @ObservationIgnored private var librarySignature = -1
    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var pages: [SeerrDiscoverCategory: Int] = [:]

    /// Fetch more once fewer than this many titles wait (a zoomed-out screen shows ~250).
    private let lowWater = 260
    private static let rotation: [SeerrDiscoverCategory] = [.trending, .popularMovies, .popularTV, .upcomingMovies, .upcomingTV]

    func item(_ mix: ExploreWall.Mix, _ cell: WallCell) -> CinemaItem? { feeds[mix]?.item(at: cell) }

    /// Assigns titles to the cells not seen before, nearest to `center` first. Returns how many stay empty.
    func reveal(_ mix: ExploreWall.Mix, _ cells: [WallCell], metrics: WallMetrics, center: CGPoint) -> Int {
        let feed = feeds[mix]
        let missing = cells.filter { !(feed?.isAssigned($0) ?? false) }
        guard !missing.isEmpty else { return 0 }
        func d(_ c: WallCell) -> CGFloat { let p = metrics.center(c); return hypot(p.x - center.x, p.y - center.y) }
        return feeds[mix, default: WallFeed()].reveal(missing.sorted { d($0) < d($1) })
    }

    /// Nothing more will come for this mix (your library is finite; Seerr may be missing or out of new titles).
    func isDry(_ mix: ExploreWall.Mix, _ app: AppModel) -> Bool {
        mix == .library || app.seerr == nil || emptyRefills >= 3
    }

    func noteInterest(_ item: CinemaItem) {
        interest.removeAll { $0.id == item.id }
        interest.insert(item, at: 0)
        if interest.count > 8 { interest.removeLast() }
    }

    /// Queues library titles not queued yet (cheap when nothing changed).
    func syncLibrary(_ app: AppModel) {
        let lib = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).filter(\.available)
        guard lib.count != librarySignature else { return }
        librarySignature = lib.count
        let entries = lib.shuffledStable(seed: "explore").map { (keys: CinemaCatalog.identityKeys($0), item: $0) }
        let a = feeds[.library, default: WallFeed()].enqueue(entries)
        let b = feeds[.everything, default: WallFeed()].enqueue(entries, interleave: true)
        if a + b > 0 { revision += 1 }
    }

    /// First batch of the session: a broad sweep of discover pages plus "more like" your latest additions.
    func start(_ app: AppModel) async {
        guard !started, !fetching, let seerr = app.seerr?.client else { return }
        started = true
        fetching = true
        await refill(app, seerr, seeds: pickSeeds(Array(CinemaCatalog.library(app).prefix(8)), limit: 4), pages: 6)
    }

    /// Called while rendering: starts a fetch in the background when `mix` is running low.
    func refillIfNeeded(_ mix: ExploreWall.Mix, _ app: AppModel, candidates: () -> [CinemaItem]) {
        guard mix != .library, !fetching, emptyRefills < 3, let seerr = app.seerr?.client,
              (feeds[mix]?.pendingCount ?? 0) < lowWater else { return }
        fetching = true
        let seeds = pickSeeds(interest + candidates(), limit: 3)
        Task { await refill(app, seerr, seeds: seeds, pages: 2) }
    }

    private func pickSeeds(_ items: [CinemaItem], limit: Int) -> [CinemaItem] {
        var out: [CinemaItem] = []
        for i in items where out.count < limit && i.tmdbID != nil {
            let k = CinemaCatalog.identityKeys(i)[0]
            if seeded.insert(k).inserted { out.append(i) }
        }
        return out
    }

    private func nextPages(_ n: Int) -> [(SeerrDiscoverCategory, Int)] {
        var out: [(SeerrDiscoverCategory, Int)] = []
        for _ in 0..<(n * Self.rotation.count) where out.count < n {
            let cat = Self.rotation[cursor % Self.rotation.count]
            cursor += 1
            let page = (pages[cat] ?? 0) + 1
            guard page <= 40 else { continue }
            pages[cat] = page
            out.append((cat, page))
        }
        return out
    }

    private func refill(_ app: AppModel, _ seerr: SeerrClient, seeds: [CinemaItem], pages n: Int) async {
        defer { fetching = false }
        let refs = seeds.compactMap { s in s.tmdbID.map { (key: CinemaCatalog.identityKeys(s)[0], id: $0, movie: s.kind == .movie) } }
        let wanted = nextPages(n)
        var batches: [(seed: String?, results: [SeerrMediaResult])] = []
        await withTaskGroup(of: (String?, [SeerrMediaResult]).self) { g in
            for r in refs {
                g.addTask { (r.key, (try? await seerr.recommendations(tmdbId: r.id, isMovie: r.movie).results) ?? []) }
                g.addTask { (r.key, (try? await seerr.similar(tmdbId: r.id, isMovie: r.movie).results) ?? []) }
            }
            for (cat, page) in wanted {
                g.addTask { (nil, (try? await seerr.discover(cat, page: page).results) ?? []) }
            }
            for await b in g { batches.append(b) }
        }
        var added = 0
        for b in batches {
            let entries = CinemaCatalog.items(for: b.results, in: app).filter { !$0.available }
                .map { (keys: CinemaCatalog.identityKeys($0), item: $0) }
            added += feeds[.discover, default: WallFeed()].enqueue(entries, seed: b.seed)
            feeds[.everything, default: WallFeed()].enqueue(entries, seed: b.seed, interleave: true)
        }
        emptyRefills = added == 0 ? emptyRefills + 1 : 0
        revision += 1
    }
}
