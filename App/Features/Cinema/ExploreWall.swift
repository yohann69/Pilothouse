import SwiftUI
import AppKit
import PilothouseKit
import PilothouseUI

/// "Explore": an endless wall of titles you fly over freely — trackpad in any direction (diagonals too),
/// mouse drag with momentum, pinch to zoom. Mixes your library with recommendations and what's trending,
/// and never shows a title twice: cells get a title the first time they're revealed (see `ExploreFeedStore`).
///
/// Built to stay at display rate: the camera lives in `ExploreViewport`, read only by `ExploreLayer`; tiles sit
/// at fixed world positions inside one container moved by a single offset, so panning re-renders the grid only
/// when a row or column of cells enters or leaves; pinching scales that container and re-lays out once at the end.
struct ExploreWall: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Mix: String, CaseIterable, Identifiable { case everything = "Everything", library = "Your Library", discover = "Discover"
        var id: String { rawValue }
    }

    @State private var vp = ExploreViewport()
    @State private var mix: Mix = .everything
    @State private var hint = true
    @State private var entered = false
    private let store = ExploreFeedStore.shared

    /// Without a request service, "Discover" has nothing to discover: show the library.
    private var shownMix: Mix { mix == .discover && app.seerr == nil ? .library : mix }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Cinema.ink
                ExploreLayer(vp: vp, store: store, mix: shownMix, size: size) { item, rect in
                    store.noteInterest(item)
                    cinema.open(item, from: rect.offsetBy(dx: vp.origin.x, dy: vp.origin.y))
                }
                .opacity(entered ? 1 : 0)
                .scaleEffect(entered ? 1 : 0.92)
                // Cinematic edge vignette.
                RadialGradient(colors: [.clear, Cinema.ink.opacity(0.92)], center: .center, startRadius: size.width * 0.25, endRadius: size.width * 0.75)
                    .allowsHitTesting(false)
                // Scrim so the top bar stays readable over the wall.
                LinearGradient(colors: [Cinema.ink.opacity(0.95), Cinema.ink.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 130).frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                ScrollCatcher(enabled: cinema.path.isEmpty && cinema.flight == nil) { dx, dy in
                    vp.pan(-dx, -dy)
                    dismissHint()
                }
                .allowsHitTesting(false)
                #if DEBUG
                ExploreBenchDriver(start: { vp.pointer = CGPoint(x: size.width / 2, y: size.height / 2) }) { dx, dy in vp.pan(dx, dy) }
                    .allowsHitTesting(false)
                #endif
            }
            .contentShape(.rect)
            // Keyboard: arrows pan one card at a time.
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { step(-vp.metrics.cellW, 0); return .handled }
            .onKeyPress(.rightArrow) { step(vp.metrics.cellW, 0); return .handled }
            .onKeyPress(.upArrow) { step(0, -vp.metrics.cellH); return .handled }
            .onKeyPress(.downArrow) { step(0, vp.metrics.cellH); return .handled }
            .accessibilityElement(children: .contain)   // the cards keep their own titles
            .accessibilityLabel("Explore wall. Use arrow keys to move.")
            .gesture(drag)
            .simultaneousGesture(magnify(size))
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): vp.pointer = p
                case .ended: vp.pointer = nil
                }
            }
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named("cinema")).origin } action: { vp.origin = $0 }
            .overlay(alignment: .top) { mixPicker.padding(.top, 70) }
            .overlay(alignment: .bottom) { if hint { hintBar } }
            .onAppear {
                // Start in the middle of the endless wall, once; coming back keeps your place (and zoom, for the session).
                vp.zoom = store.zoom
                if cinema.exploreCamera == nil { cinema.exploreCamera = CGPoint(x: vp.metrics.cellW * 40, y: vp.metrics.cellH * 40) }
                vp.camera = cinema.exploreCamera ?? .zero
                store.syncLibrary(app)
            }
            .onDisappear {
                vp.stop()
                cinema.exploreCamera = vp.camera
                store.zoom = vp.zoom
            }
        }
        .ignoresSafeArea()
        .task {
            withAnimation(.spring(response: 0.9, dampingFraction: 0.8)) { entered = true }
            await store.start(app)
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
                if vp.dragStart == nil { vp.stop(); vp.dragStart = vp.camera }
                let s = vp.dragStart!
                vp.move(to: CGPoint(x: s.x - v.translation.width / vp.pinch, y: s.y - v.translation.height / vp.pinch))
                dismissHint()
            }
            .onEnded { v in
                vp.dragStart = nil
                guard !reduceMotion else { return }
                // Glide on with the release velocity, slowing down naturally.
                vp.fling(CGVector(dx: v.translation.width - v.predictedEndTranslation.width, dy: v.translation.height - v.predictedEndTranslation.height))
            }
    }

    private func magnify(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if vp.zoomStart == nil { vp.stop(); vp.zoomStart = vp.zoom }
                let target = min(ExploreViewport.zoomRange.upperBound, max(ExploreViewport.zoomRange.lowerBound, vp.zoomStart! * v.magnification))
                vp.pinch = target / vp.zoom
            }
            .onEnded { _ in
                vp.zoomStart = nil
                vp.commitPinch(size)
            }
    }

    private func step(_ dx: CGFloat, _ dy: CGFloat) {
        if reduceMotion { vp.pan(dx, dy) } else { vp.fling(CGVector(dx: dx, dy: dy), tau: 0.11) }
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
}

/// The moving part of the wall. Re-evaluated on every camera change, so it does the cheap work only: find the
/// visible cells, hand new ones a title, and move the grid with one offset (and one scale while pinching).
private struct ExploreLayer: View {
    let vp: ExploreViewport
    let store: ExploreFeedStore
    let mix: ExploreWall.Mix
    let size: CGSize
    let open: (CinemaItem, CGRect) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: vp.glide == nil)) { tl in
            content(vp.position(at: tl.date))
        }
    }

    @ViewBuilder
    private func content(_ cam: CGPoint) -> some View {
        #if DEBUG
        let _ = ExploreBench.wallBodies += 1
        #endif
        let m = vp.metrics, s = vp.pinch
        let half = CGPoint(x: size.width / 2, y: size.height / 2)
        let center = CGPoint(x: cam.x + half.x, y: cam.y + half.y)
        let range = m.range(CGRect(x: center.x - half.x / s, y: center.y - half.y / s, width: size.width / s, height: size.height / s))
        let cells = range.cells
        let revision = store.revision
        let empty = store.reveal(mix, cells, metrics: m, center: center)
        let hot = hotCells(m, cam: cam)
        let _ = store.refillIfNeeded(mix, app) { leadingEdge(cells, m, center: center, hot: hot) }
        let dry = store.isDry(mix, app)
        ZStack {
            WallGrid(range: range, cells: cells, metrics: m, hot: hot, mix: mix, revision: revision, loading: !dry, store: store) { cell, item in
                // Where the card is on screen right now, for the flight into the title page.
                let c = m.center(cell), cam = vp.position(at: .now), p = vp.pinch
                let x = half.x + (c.x - cam.x - half.x) * p, y = half.y + (c.y - cam.y - half.y) * p
                open(item, CGRect(x: x - m.cardW * p / 2, y: y - m.cardH * p / 2, width: m.cardW * p, height: m.cardH * p))
            }
            .equatable()
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .offset(x: -cam.x, y: -cam.y)
            .scaleEffect(s, anchor: .center)
            if empty > 0 && dry { endCard }
        }
        .frame(width: size.width, height: size.height)
    }

    /// Emphasis (0…1) of the few cards near the pointer: a soft bump that grows them a little and lifts the dimming.
    /// Quantised, and zero beyond a couple of cells, so the other cards' inputs don't change and they aren't redrawn.
    private func hotCells(_ m: WallMetrics, cam: CGPoint) -> [WallCell: CGFloat] {
        guard let p = vp.pointer, !reduceMotion else { return [:] }
        let s = vp.pinch
        let w = CGPoint(x: cam.x + size.width / 2 + (p.x - size.width / 2) / s, y: cam.y + size.height / 2 + (p.y - size.height / 2) / s)
        let r = Int(floor(w.y / m.cellH)), c = Int(floor(w.x / m.cellW))
        var out: [WallCell: CGFloat] = [:]
        for row in (r - 2)...(r + 2) {
            for col in (c - 2)...(c + 2) {
                let cell = WallCell(row: row, col: col)
                let e = magnification(m.center(cell), w, m)
                if e >= 0.04 { out[cell] = (e * 40).rounded() / 40 }
            }
        }
        return out
    }

    private func magnification(_ center: CGPoint, _ p: CGPoint, _ m: WallMetrics) -> CGFloat {
        let dx = (center.x - p.x) / (m.cellW * 1.15), dy = (center.y - p.y) / (m.cellH * 0.95)
        return exp(-(dx * dx + dy * dy))
    }

    /// Titles to ask "more like this" for: the one under the pointer, then those at the edge you're moving toward.
    private func leadingEdge(_ cells: [WallCell], _ m: WallMetrics, center: CGPoint, hot: [WallCell: CGFloat]) -> [CinemaItem] {
        let h = vp.heading
        let ordered = cells.map { c -> (WallCell, CGFloat) in
            let p = m.center(c)
            return (c, (p.x - center.x) * h.dx + (p.y - center.y) * h.dy)
        }.sorted { $0.1 > $1.1 }.map(\.0)
        let pointed = hot.max { $0.value < $1.value }.map { [$0.key] } ?? []
        return (pointed + ordered.prefix(24)).compactMap { store.item(mix, $0) }
    }

    private var endCard: some View {
        VStack(spacing: 6) {
            Text(mix == .library ? "That's your whole library" : "That's all for now")
                .font(.system(size: 15, weight: .bold))
            Text(mix == .library ? "Pan back, or switch to Everything to discover more." : "Pan back to what you've seen, or come back later.")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Cinema.paper.opacity(0.7))
        }
        .foregroundStyle(Cinema.paper)
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background(.black.opacity(0.6), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)))
        .transition(.opacity)
        .allowsHitTesting(false)
    }
}

/// The tiles, at fixed world positions. Equatable: skipped entirely unless the visible cells, the zoom, the cards
/// near the pointer or the feed change. Tiles are equatable too, so only the ones whose inputs changed redraw.
private struct WallGrid: View, Equatable {
    let range: WallRange
    let cells: [WallCell]
    let metrics: WallMetrics
    let hot: [WallCell: CGFloat]
    let mix: ExploreWall.Mix
    let revision: Int
    let loading: Bool
    let store: ExploreFeedStore
    let open: (WallCell, CinemaItem) -> Void

    static func == (a: WallGrid, b: WallGrid) -> Bool {
        a.range == b.range && a.metrics == b.metrics && a.hot == b.hot && a.mix == b.mix && a.revision == b.revision && a.loading == b.loading
    }

    var body: some View {
        #if DEBUG
        let _ = ExploreBench.gridBodies += 1
        #endif
        // Posters at the size they're drawn (2× for Retina), one bucket per zoom band so the cache keeps hitting.
        let pixels = metrics.zoom > 1.05 ? 480 : 300
        ZStack(alignment: .topLeading) {
            ForEach(cells, id: \.self) { cell in
                let e = hot[cell] ?? 0
                Group {
                    if let item = store.item(mix, cell) {
                        ExploreTile(item: item, cell: cell, width: metrics.cardW, pixels: pixels, emphasis: e, open: open).equatable()
                    } else if loading {
                        RoundedRectangle(cornerRadius: 10).fill(Cinema.paper.opacity(0.04))
                            .frame(width: metrics.cardW, height: metrics.cardH)
                    }
                }
                .zIndex(Double(e))
                .position(metrics.center(cell))
            }
        }
    }
}

private struct ExploreTile: View, Equatable {
    let item: CinemaItem
    let cell: WallCell
    let width: CGFloat
    let pixels: Int
    let emphasis: CGFloat
    let open: (WallCell, CinemaItem) -> Void
    @Environment(CinemaState.self) private var cinema

    static func == (a: ExploreTile, b: ExploreTile) -> Bool {
        a.item == b.item && a.cell == b.cell && a.width == b.width && a.pixels == b.pixels && a.emphasis == b.emphasis
    }

    var body: some View {
        #if DEBUG
        let _ = ExploreBench.tileBodies += 1
        #endif
        let e = emphasis
        Button { open(cell, item) } label: {
            RemoteImage(item.posters, pixelWidth: pixels) { PosterFallback(item: item) }
                .frame(width: width, height: width * 1.5)
                .overlay(Color.black.opacity(0.24 * (1 - e)))     // dim the wall, light up what's near the pointer
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .bottomLeading) {
                    if e > 0.75 {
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
                    if !item.available { Circle().fill(Cinema.ember).frame(width: 7, height: 7).padding(8) }
                }
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.06 + 0.3 * e)))
                // Shadow only under the cards near the pointer, cast by a plain shape rather than the artwork.
                .background {
                    if e > 0 {
                        RoundedRectangle(cornerRadius: 10).fill(.black)
                            .shadow(color: .black.opacity(0.55 * e), radius: 4 + 14 * e, y: 4 + 8 * e)
                    }
                }
        }
        .buttonStyle(.plain)
        .scaleEffect(1 + 0.12 * e)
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
