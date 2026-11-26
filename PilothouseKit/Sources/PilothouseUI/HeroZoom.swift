import SwiftUI

/// Poster → page "hero zoom" (macOS has no native navigation zoom transition).
/// A snapshot of the clicked artwork springs from its on-screen frame to fill the content area
/// while the destination page appears beneath it, then dissolves away.
@MainActor
@Observable
public final class HeroZoom {
    public static let coordinateSpace = "pilothouse.hero"

    struct Flight: Identifiable, Equatable {
        let id = UUID()
        let from: CGRect
        let urls: [URL]
        let radius: CGFloat
    }

    var flight: Flight?
    var expanded = false

    public init() {}

    /// Start a zoom from `frame` (in the hero coordinate space), then run `navigate`.
    public func launch(from frame: CGRect, urls: [URL?], cornerRadius: CGFloat = Radius.poster, reduceMotion: Bool, navigate: @escaping () -> Void) {
        let list = urls.compactMap { $0 }
        guard !reduceMotion, frame.width > 0, !list.isEmpty else {
            withAnimation(Motion.gentle) { navigate() }
            return
        }
        let f = Flight(from: frame, urls: list, radius: cornerRadius)
        flight = f
        expanded = false
        // Let the overlay render at the source frame, then expand and navigate together.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            withAnimation(Motion.bold) { expanded = true }
            navigate()
            try? await Task.sleep(for: .milliseconds(520))
            if flight?.id == f.id {
                withAnimation(Motion.gentle) { flight = nil }
            }
        }
    }
}

private struct HeroZoomOverlay: View {
    let state: HeroZoom

    var body: some View {
        GeometryReader { geo in
            if let f = state.flight {
                let target = CGRect(origin: .zero, size: geo.size)
                let rect = state.expanded ? target : f.from
                RemoteImage(f.urls, pixelWidth: 800) { Rectangle().fill(.black) }
                    .frame(width: rect.width, height: rect.height)
                    .clipShape(.rect(cornerRadius: state.expanded ? 0 : f.radius, style: .continuous))
                    .opacity(state.expanded ? 0.0 : 1)
                    .blur(radius: state.expanded ? 18 : 0)
                    .position(x: rect.midX, y: rect.midY)
                    .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }
}

public extension View {
    /// Hosts hero-zoom flights for everything inside. Put it on the content area.
    func heroZoomContainer(_ state: HeroZoom) -> some View {
        self
            .coordinateSpace(.named(HeroZoom.coordinateSpace))
            .overlay { HeroZoomOverlay(state: state) }
    }
}

/// A button that launches a hero zoom from its own frame before navigating.
public struct HeroButton<Label: View>: View {
    let urls: [URL?]
    let cornerRadius: CGFloat
    let state: HeroZoom
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @State private var frame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(urls: [URL?], state: HeroZoom, cornerRadius: CGFloat = Radius.poster, action: @escaping () -> Void,
                @ViewBuilder label: @escaping () -> Label) {
        self.urls = urls; self.state = state; self.cornerRadius = cornerRadius; self.action = action; self.label = label
    }

    public var body: some View {
        Button {
            state.launch(from: frame, urls: urls, cornerRadius: cornerRadius, reduceMotion: reduceMotion, navigate: action)
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { proxy in
            // Measure the artwork area (top square of a poster card), not the caption.
            let f = proxy.frame(in: .named(HeroZoom.coordinateSpace))
            return f
        } action: { frame = $0 }
    }
}
