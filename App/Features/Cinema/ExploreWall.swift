import SwiftUI
import AppKit
import PilothouseKit
import PilothouseUI

/// "Explore": an endless wall of titles you fly over freely — trackpad in any direction (diagonals too),
/// mouse drag with momentum, pinch to zoom. Mixes your library with recommendations and what's trending.
/// Only the tiles on screen exist, so it stays fluid with any library size.
struct ExploreWall: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Mix: String, CaseIterable, Identifiable { case everything = "Everything", library = "Your Library", discover = "Discover"
        var id: String { rawValue }
    }

    @State private var camera: CGPoint = .zero          // world offset of the window's top-left
    @State private var dragStart: CGPoint?
    @State private var zoom: CGFloat = 1
    @State private var zoomStart: CGFloat?
    @State private var pointer: CGPoint?                // in window coordinates
    @State private var discover: [CinemaItem] = []
    @State private var mix: Mix = .everything
    @State private var hint = true
    @State private var entered = false
    @State private var momentum: Task<Void, Never>?

    private var cardW: CGFloat { 150 * zoom }
    private var cardH: CGFloat { cardW * 1.5 }
    private var gap: CGFloat { 24 * zoom }
    private var cellW: CGFloat { cardW + gap }
    private var cellH: CGFloat { cardH + gap }

    private var pool: [CinemaItem] {
        let lib = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).filter(\.available).shuffledStable(seed: "explore")
        switch mix {
        case .library: return lib
        case .discover: return discover.isEmpty ? lib : discover
        case .everything:
            // Interleave: roughly one library title for every discovery, so the wall feels both familiar and new.
            var out: [CinemaItem] = []
            var a = lib.makeIterator(), b = discover.makeIterator()
            while true {
                let x = a.next(), y = b.next()
                if x == nil && y == nil { break }
                if let x { out.append(x) }
                if let y { out.append(y) }
            }
            return out
        }
    }

    var body: some View {
        let items = pool
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Cinema.ink
                if !items.isEmpty {
                    let c0 = Int(floor(camera.x / cellW)) - 1, c1 = Int(ceil((camera.x + size.width) / cellW)) + 1
                    let r0 = Int(floor(camera.y / cellH)) - 1, r1 = Int(ceil((camera.y + size.height) / cellH)) + 1
                    ForEach(r0...r1, id: \.self) { r in
                        ForEach(c0...c1, id: \.self) { c in
                            let item = items[Self.index(r, c, items.count)]
                            let x = CGFloat(c) * cellW + (r.isMultiple(of: 2) ? 0 : cellW / 2) - camera.x + cardW / 2
                            let y = CGFloat(r) * cellH - camera.y + cardH / 2
                            let m = magnification(CGPoint(x: x, y: y), size)
                            ExploreTile(item: item, width: cardW, emphasis: m)
                                .scaleEffect((entered ? 1 : 0.5) * (1 + 0.55 * m))
                                .opacity(entered ? 1 : 0)
                                .zIndex(Double(m))
                                .position(x: x, y: y)
                        }
                    }
                }
                // Cinematic edge vignette.
                RadialGradient(colors: [.clear, Cinema.ink.opacity(0.92)], center: .center, startRadius: size.width * 0.25, endRadius: size.width * 0.75)
                    .allowsHitTesting(false)
                // Scrim so the top bar stays readable over the wall.
                LinearGradient(colors: [Cinema.ink.opacity(0.95), Cinema.ink.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 130).frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                ScrollCatcher(enabled: cinema.path.isEmpty && cinema.flight == nil) { dx, dy in
                    momentum?.cancel()
                    camera.x -= dx
                    camera.y -= dy
                    dismissHint()
                }
                .allowsHitTesting(false)
            }
            .contentShape(.rect)
            // Keyboard: arrows pan one card at a time.
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { withAnimation(Cinema.glide) { camera.x -= cellW }; return .handled }
            .onKeyPress(.rightArrow) { withAnimation(Cinema.glide) { camera.x += cellW }; return .handled }
            .onKeyPress(.upArrow) { withAnimation(Cinema.glide) { camera.y -= cellH }; return .handled }
            .onKeyPress(.downArrow) { withAnimation(Cinema.glide) { camera.y += cellH }; return .handled }
            .accessibilityElement(children: .contain)   // the cards keep their own titles
            .accessibilityLabel("Explore wall. Use arrow keys to move.")
            .gesture(drag)
            .simultaneousGesture(magnify)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): pointer = p
                case .ended: pointer = nil
                }
            }
            .overlay(alignment: .top) { mixPicker.padding(.top, 70) }
            .overlay(alignment: .bottom) { if hint { hintBar } }
            .onAppear {
                // Start in the middle of the endless wall, once; coming back keeps your place.
                if cinema.exploreCamera == nil { cinema.exploreCamera = CGPoint(x: cellW * 40, y: cellH * 40) }
                camera = cinema.exploreCamera ?? .zero
            }
            .onChange(of: camera) { _, c in cinema.exploreCamera = c }
        }
        .ignoresSafeArea()
        .task {
            withAnimation(.spring(response: 0.9, dampingFraction: 0.8)) { entered = true }
            await loadDiscover()
        }
        .task {
            try? await Task.sleep(for: .seconds(6))
            dismissHint()
        }
    }

    // MARK: Input

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                momentum?.cancel()
                if dragStart == nil { dragStart = camera }
                camera = CGPoint(x: dragStart!.x - v.translation.width, y: dragStart!.y - v.translation.height)
                dismissHint()
            }
            .onEnded { v in
                dragStart = nil
                // Glide on with the release velocity, slowing down naturally.
                let vx = (v.predictedEndTranslation.width - v.translation.width), vy = (v.predictedEndTranslation.height - v.translation.height)
                glide(CGPoint(x: -vx, y: -vy))
            }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if zoomStart == nil { zoomStart = zoom }
                let old = zoom
                zoom = min(1.9, max(0.55, zoomStart! * v.magnification))
                // Keep the centre of the window anchored while zooming.
                camera.x = (camera.x + 600) * zoom / old - 600
                camera.y = (camera.y + 400) * zoom / old - 400
            }
            .onEnded { _ in zoomStart = nil }
    }

    private func glide(_ distance: CGPoint) {
        guard !reduceMotion else { return }
        momentum?.cancel()
        momentum = Task { @MainActor in
            var remaining = distance
            for _ in 0..<60 {
                if Task.isCancelled { return }
                let step = CGPoint(x: remaining.x * 0.12, y: remaining.y * 0.12)
                camera.x += step.x; camera.y += step.y
                remaining.x -= step.x; remaining.y -= step.y
                if abs(remaining.x) < 0.5 && abs(remaining.y) < 0.5 { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func magnification(_ center: CGPoint, _ size: CGSize) -> CGFloat {
        guard let p = pointer, !reduceMotion else { return 0 }
        let dx = (center.x - p.x) / (cellW * 1.6), dy = (center.y - p.y) / (cellH * 1.25)
        return exp(-(dx * dx + dy * dy))
    }

    /// Spreads titles so neighbours rarely repeat.
    private static func index(_ r: Int, _ c: Int, _ n: Int) -> Int {
        let v = (r &* 7919 &+ c &* 104_729) % n
        return v < 0 ? v + n : v
    }

    private func dismissHint() {
        guard hint else { return }
        withAnimation(Cinema.glide) { hint = false }
    }

    // MARK: Chrome

    private var mixPicker: some View {
        HStack(spacing: 4) {
            ForEach(Mix.allCases) { m in
                Button { withAnimation(Cinema.glide) { mix = m } } label: {
                    Text(m.rawValue).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(mix == m ? Cinema.ink : Cinema.paper)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(mix == m ? AnyShapeStyle(Cinema.paper) : AnyShapeStyle(.clear), in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.black.opacity(0.55), in: .capsule)
        .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
    }

    private var hintBar: some View {
        HStack(spacing: 18) {
            Label("Swipe in any direction", systemImage: "hand.draw")
            Label("Pinch to zoom", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
            Label("Hover to look closer", systemImage: "eye")
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(Cinema.paper)
        .padding(.horizontal, 22).padding(.vertical, 12)
        .background(.black.opacity(0.6), in: .capsule)
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .padding(.bottom, 30)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Data

    private func loadDiscover() async {
        guard let seerr = app.seerr?.client else { return }
        var results: [SeerrMediaResult] = []
        await withTaskGroup(of: [SeerrMediaResult].self) { g in
            for cat in [SeerrDiscoverCategory.trending, .popularMovies, .popularTV] {
                g.addTask { (try? await seerr.discover(cat).results) ?? [] }
                g.addTask { (try? await seerr.discover(cat, page: 2).results) ?? [] }
            }
            // Recommendations seeded by what you added most recently.
            for seed in CinemaCatalog.library(app).filter({ $0.tmdbID != nil }).prefix(4) {
                let id = seed.tmdbID!, movie = seed.kind == .movie
                g.addTask { (try? await seerr.recommendations(tmdbId: id, isMovie: movie).results) ?? [] }
            }
            for await r in g { results += r }
        }
        var seen = Set<Int>()
        let items = results.filter { $0.posterPath != nil && ($0.mediaType == "movie" || $0.mediaType == "tv" || $0.mediaType == nil) && seen.insert($0.id).inserted }
            .map { CinemaCatalog.item(for: $0, in: app) }
            .filter { !$0.available }
            .shuffledStable(seed: "discover")
        withAnimation(Cinema.reveal) { discover = items }
    }
}

private struct ExploreTile: View {
    let item: CinemaItem
    let width: CGFloat
    let emphasis: CGFloat
    @Environment(CinemaState.self) private var cinema
    @State private var frame: CGRect = .zero

    var body: some View {
        Button { cinema.open(item, from: frame) } label: {
            RemoteImage(item.posters, pixelWidth: 300) { PosterFallback(item: item) }
                .frame(width: width, height: width * 1.5)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .bottomLeading) {
                    if emphasis > 0.8 {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 11, weight: .bold)).lineLimit(1)
                            if !item.available { Text("Discover").font(.system(size: 9, weight: .heavy)).foregroundStyle(Cinema.ember) }
                        }
                        .foregroundStyle(Cinema.paper)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.black.opacity(0.72), in: .rect(cornerRadius: 6))
                        .padding(6)
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !item.available {
                        Circle().fill(Cinema.ember).frame(width: 7, height: 7).padding(8).help("Not in your library")
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.06 + 0.3 * emphasis)))
                .shadow(color: .black.opacity(0.3 + 0.4 * emphasis), radius: 6 + 20 * emphasis, y: 4 + 12 * emphasis)
                .brightness(-0.18 * (1 - emphasis))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("cinema")) } action: { frame = $0 }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.spokenDescription(cinema.index))
    }
}

/// Receives raw scroll-wheel / trackpad deltas on both axes at once (SwiftUI scroll views lock to one axis).
struct ScrollCatcher: NSViewRepresentable {
    var enabled: Bool = true
    var onScroll: (CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.install(on: v)
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { context.coordinator.onScroll = onScroll; context.coordinator.enabled = enabled }
    static func dismantleNSView(_ v: NSView, coordinator: Coordinator) { coordinator.remove() }
    func makeCoordinator() -> Coordinator { Coordinator(onScroll: onScroll) }

    final class Coordinator {
        var onScroll: (CGFloat, CGFloat) -> Void
        var enabled = true
        private var monitor: Any?
        private weak var view: NSView?
        init(onScroll: @escaping (CGFloat, CGFloat) -> Void) { self.onScroll = onScroll }

        func install(on v: NSView) {
            view = v
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                // Only while Explore is the visible page: never steal scrolling from a title page pushed on top.
                guard let self, self.enabled, let view = self.view, let window = view.window, e.window === window else { return e }
                let p = view.convert(e.locationInWindow, from: nil)
                guard view.bounds.contains(p) else { return e }
                let scale: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 14
                self.onScroll(e.scrollingDeltaX * scale, e.scrollingDeltaY * scale)
                return nil
            }
        }
        func remove() { if let m = monitor { NSEvent.removeMonitor(m) }; monitor = nil }
    }
}
