import SwiftUI
import AppKit

/// Two-finger swipe from left to right goes back, like Safari. It only takes over when nothing under the
/// pointer can scroll further left (a shelf already at its start, a page with no horizontal scroll), and a
/// chevron follows the fingers so the gesture is visible and can be abandoned.
struct SwipeBack: ViewModifier {
    var enabled: Bool
    var action: () -> Void
    @State private var progress: CGFloat = 0      // 0…1 (1 = will go back on release)

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .leading) {
                if progress > 0.02 {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(progress >= 1 ? Color.white : Color.white.opacity(0.75))
                        .frame(width: 46, height: 46)
                        .background(progress >= 1 ? Color.accentColor : Color.black.opacity(0.45), in: .circle)
                        .overlay(Circle().strokeBorder(.white.opacity(0.2)))
                        .scaleEffect(0.6 + 0.4 * min(progress, 1))
                        .offset(x: -40 + 70 * min(progress, 1))
                        .opacity(Double(min(progress * 1.6, 1)))
                        .shadow(color: .black.opacity(0.4), radius: 12)
                        .allowsHitTesting(false)
                        .animation(.interactiveSpring(response: 0.18), value: progress >= 1)
                }
            }
            .background(SwipeCatcher(enabled: enabled, progress: $progress, action: action))
    }
}

extension View {
    func swipeBack(enabled: Bool = true, perform action: @escaping () -> Void) -> some View {
        modifier(SwipeBack(enabled: enabled, action: action))
    }
}

private struct SwipeCatcher: NSViewRepresentable {
    var enabled: Bool
    @Binding var progress: CGFloat
    var action: () -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.view = v
        context.coordinator.install()
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.action = action
        context.coordinator.progress = $progress
    }
    static func dismantleNSView(_ v: NSView, coordinator: Coordinator) { coordinator.remove() }
    func makeCoordinator() -> Coordinator { Coordinator(enabled: enabled, progress: $progress, action: action) }

    final class Coordinator {
        var enabled: Bool
        var progress: Binding<CGFloat>
        var action: () -> Void
        weak var view: NSView?
        private var monitor: Any?
        private var travel: CGFloat = 0
        private var tracking = false
        private var decided = false
        private let distance: CGFloat = 140   // points of finger travel to commit

        init(enabled: Bool, progress: Binding<CGFloat>, action: @escaping () -> Void) {
            self.enabled = enabled; self.progress = progress; self.action = action
        }

        func install() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self else { return e }
                return self.handle(e) ? nil : e
            }
        }
        func remove() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }

        /// Returns true when the event is consumed by the back gesture.
        private func handle(_ e: NSEvent) -> Bool {
            guard enabled, let view, let window = view.window, e.window === window, e.hasPreciseScrollingDeltas else { return false }
            guard view.bounds.contains(view.convert(e.locationInWindow, from: nil)) else { return false }
            if e.phase == .began {
                tracking = false; decided = false; travel = 0
            }
            // Finger movement, whatever the "natural scrolling" setting: positive = fingers moving right.
            let fingerDX = e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX
            if !decided, e.phase == .began || e.phase == .changed {
                // Decide once per gesture: mostly horizontal, rightwards, and nothing to scroll back to.
                guard abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) * 1.4 else {
                    if abs(e.scrollingDeltaY) > 2 { decided = true }   // a vertical scroll: leave it alone
                    return false
                }
                decided = true
                tracking = fingerDX > 0 && !canScrollLeft(at: e.locationInWindow, in: window)
            }
            if e.phase == .ended || e.phase == .cancelled {
                if tracking {
                    let commit = travel >= distance
                    tracking = false
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { progress.wrappedValue = 0 }
                    if commit && e.phase == .ended { action() }
                    return true
                }
                return false
            }
            guard tracking else { return false }
            if !e.momentumPhase.isEmpty { return true }   // swallow the inertia of a tracked gesture
            travel = max(0, travel + fingerDX)
            progress.wrappedValue = travel / distance
            return true
        }

        /// Whether a horizontal scroll view under the pointer is scrolled past its leading edge.
        private func canScrollLeft(at point: NSPoint, in window: NSWindow) -> Bool {
            guard let root = window.contentView, var v = root.hitTest(root.convert(point, from: nil)) else { return false }
            while true {
                if let sv = v as? NSScrollView, let doc = sv.documentView,
                   doc.frame.width > sv.contentView.bounds.width + 1, sv.contentView.bounds.origin.x > 1 {
                    return true
                }
                guard let parent = v.superview else { return false }
                v = parent
            }
        }
    }
}
