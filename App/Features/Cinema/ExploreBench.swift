#if DEBUG
import SwiftUI
import AppKit
import QuartzCore

/// DEBUG-only measurement for the Explore wall. `PILOTHOUSE_EXPLORE_BENCH=<file>` runs a synthetic, display-link driven
/// pan (5 s, ~1 400 pt/s, curving through every direction, pointer resting mid-window) a few seconds after the wall
/// appears, then writes frame-interval stats and body-evaluation counts to <file>.
@MainActor
enum ExploreBench {
    static let output = ProcessInfo.processInfo.environment["PILOTHOUSE_EXPLORE_BENCH"]
    static var wallBodies = 0
    static var gridBodies = 0
    static var tileBodies = 0

    static func reset() { wallBodies = 0; gridBodies = 0; tileBodies = 0 }
}

struct ExploreBenchDriver: NSViewRepresentable {
    var start: () -> Void
    var step: (CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> Driver { Driver() }
    func updateNSView(_ v: Driver, context: Context) { v.start = start; v.step = step }

    final class Driver: NSView {
        var start: () -> Void = {}
        var step: (CGFloat, CGFloat) -> Void = { _, _ in }
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0
        private var intervals: [Double] = []
        private var frames = 0
        private var began = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, ExploreBench.output != nil, !began else { return }
            began = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.run() }
        }

        private func run() {
            start()
            ExploreBench.reset()
            let l = displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }

        @objc private func tick(_ l: CADisplayLink) {
            if last > 0 { intervals.append(l.timestamp - last) }
            last = l.timestamp
            frames += 1
            let t = Double(frames) / 120
            let speed = 12.0   // pt per 120 Hz frame
            step(speed * cos(t * 1.3), speed * sin(t * 1.3))
            if frames >= 600 { finish(nominal: l.duration) }
        }

        private func finish(nominal: CFTimeInterval) {
            link?.invalidate(); link = nil
            let ms = intervals.map { $0 * 1000 }.sorted()
            let nominalMs = nominal * 1000
            let avg = ms.reduce(0, +) / Double(max(ms.count, 1))
            let p95 = ms.isEmpty ? 0 : ms[Int(Double(ms.count - 1) * 0.95)]
            let hitches = ms.filter { $0 > nominalMs * 1.5 }.count
            let elapsed = ms.reduce(0, +) / 1000
            let report = """
            explore-bench frames=\(frames) elapsed=\(String(format: "%.2f", elapsed))s nominal=\(String(format: "%.2f", nominalMs))ms \
            fps=\(String(format: "%.1f", Double(intervals.count) / max(elapsed, 0.001))) avg=\(String(format: "%.2f", avg))ms \
            p95=\(String(format: "%.2f", p95))ms max=\(String(format: "%.2f", ms.last ?? 0))ms hitches(>1.5x)=\(hitches) \
            wallBodies=\(ExploreBench.wallBodies) gridBodies=\(ExploreBench.gridBodies) tileBodies=\(ExploreBench.tileBodies)

            """
            if let path = ExploreBench.output { try? report.write(toFile: path, atomically: true, encoding: .utf8) }
            NSLog("%@", report)
        }
    }
}
#endif
