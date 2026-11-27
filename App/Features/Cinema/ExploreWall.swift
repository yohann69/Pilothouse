import SwiftUI
import PilothouseKit
import PilothouseUI

/// "Explore": the whole library as one huge wall you fly over. Scroll or drag in any direction;
/// posters under the pointer swell like a magnifying lens (the Dock's magnification, in two dimensions),
/// and the whole wall leans gently toward the pointer.
struct ExploreWall: View {
    @Environment(AppModel.self) private var app
    @Environment(CinemaState.self) private var cinema
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pointer: CGPoint?            // in wall coordinates
    @State private var viewPointer: CGPoint = .zero // -0.5…0.5 in the window, for the lean
    @State private var hintVisible = true
    @State private var entered = false

    private let cardW: CGFloat = 150
    private var cardH: CGFloat { cardW * 1.5 }
    private let gap: CGFloat = 26

    var body: some View {
        let base = CinemaCatalog.movies(app).filter(\.available) + CinemaCatalog.shows(app).filter(\.available)
        // Repeat the library so the wall always feels bigger than the window.
        let tiles: [CinemaItem] = base.isEmpty ? [] : Array(repeating: base.shuffledStable(seed: "explore"), count: max(1, 160 / max(1, base.count) + 1)).flatMap { $0 }
        let columns = max(8, Int(Double(tiles.count).squareRoot() * 1.5))
        let rows = Int(ceil(Double(tiles.count) / Double(columns)))
        let size = CGSize(width: CGFloat(columns) * (cardW + gap) + cardW, height: CGFloat(rows) * (cardH + gap) + 200)

        GeometryReader { geo in
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(tiles.enumerated()), id: \.offset) { i, item in
                        let r = i / columns, c = i % columns
                        let center = CGPoint(x: CGFloat(c) * (cardW + gap) + cardW / 2 + (r.isMultiple(of: 2) ? 0 : (cardW + gap) / 2) + 60,
                                             y: CGFloat(r) * (cardH + gap) + cardH / 2 + 110)
                        let m = magnification(center)
                        WallTile(item: item, width: cardW, emphasis: m)
                            .scaleEffect(entered ? 1 + 0.75 * m : 0.6)
                            .opacity(entered ? 1 : 0)
                            .zIndex(m)
                            .position(center)
                            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.75), value: m)
                            .animation(.spring(response: 0.9, dampingFraction: 0.8).delay(Double((r + c) % 14) * 0.03), value: entered)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(.rect)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): pointer = p
                    case .ended: pointer = nil
                    }
                }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center)
            .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(viewPointer.x) * 5), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
            .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(-viewPointer.y) * 4), axis: (x: 1, y: 0, z: 0), perspective: 0.4)
            .onContinuousHover { phase in
                withAnimation(.spring(response: 1.2, dampingFraction: 0.9)) {
                    if case .active(let p) = phase {
                        viewPointer = CGPoint(x: p.x / geo.size.width - 0.5, y: p.y / geo.size.height - 0.5)
                    } else { viewPointer = .zero }
                }
            }
            .overlay(alignment: .bottom) {
                if hintVisible {
                    HStack(spacing: 18) {
                        Label("Scroll or drag to fly", systemImage: "hand.draw")
                        Label("Hover to look closer", systemImage: "eye")
                        Label("Click to open", systemImage: "cursorarrow.click")
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Cinema.paper)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(.black.opacity(0.55), in: .capsule)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
                    .padding(.bottom, 30)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            // Edge vignette keeps it cinematic and hides the wall's borders.
            .overlay {
                RadialGradient(colors: [.clear, Cinema.ink.opacity(0.95)], center: .center, startRadius: geo.size.width * 0.22, endRadius: geo.size.width * 0.72)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .task {
            withAnimation { entered = true }
            try? await Task.sleep(for: .seconds(5))
            withAnimation(Cinema.glide) { hintVisible = false }
        }
    }

    /// 0…1: how close a tile is to the pointer (gaussian falloff).
    private func magnification(_ center: CGPoint) -> CGFloat {
        guard let p = pointer, !reduceMotion else { return 0 }
        let dx = (center.x - p.x) / 260, dy = (center.y - p.y) / 320
        return exp(-(dx * dx + dy * dy))
    }
}

private struct WallTile: View {
    let item: CinemaItem
    let width: CGFloat
    let emphasis: CGFloat
    @Environment(CinemaState.self) private var cinema

    var body: some View {
        Button { cinema.open(item) } label: {
            RemoteImage(item.posters, pixelWidth: 400) { PosterFallback(item: item) }
                .frame(width: width, height: width * 1.5)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08 + 0.3 * emphasis)))
                .overlay(alignment: .bottomLeading) {
                    if emphasis > 0.82 {
                        Text(item.title).font(.system(size: 11, weight: .bold)).foregroundStyle(Cinema.paper)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.7), in: .capsule)
                            .padding(6)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                .shadow(color: .black.opacity(0.35 + 0.35 * emphasis), radius: 8 + 22 * emphasis, y: 6 + 12 * emphasis)
                .brightness(-0.25 * (1 - emphasis) * 0.6)
        }
        .buttonStyle(.plain)
    }
}
