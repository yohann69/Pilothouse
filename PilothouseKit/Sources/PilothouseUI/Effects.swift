import SwiftUI

// MARK: - Shimmer (skeleton loading)

public extension View {
    /// A soft moving highlight for skeleton placeholders. Static under Reduce Motion.
    func shimmering(active: Bool = true) -> some View { modifier(Shimmer(active: active)) }

    /// Skeleton: keeps the final geometry, hides content, shimmers.
    func skeleton(_ isLoading: Bool, cornerRadius: CGFloat = Radius.chip) -> some View {
        self
            .opacity(isLoading ? 0 : 1)
            .overlay {
                if isLoading {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.quaternary).shimmering()
                }
            }
            .accessibilityHidden(isLoading)
    }
}

private struct Shimmer: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        if !active || reduceMotion {
            content
        } else {
            content
                .overlay {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.14), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.6)
                            .offset(x: phase * geo.size.width * 1.6)
                            .blendMode(.plusLighter)
                    }
                    .allowsHitTesting(false)
                    .clipped()
                }
                .onAppear {
                    withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
                }
        }
    }
}

// MARK: - Staggered entrance

public extension View {
    /// Rise-and-fade the first time a view appears, delayed by its position in a group.
    func staggeredAppear(index: Int, enabled: Bool = true) -> some View { modifier(StaggeredAppear(index: index, enabled: enabled)) }
}

private struct StaggeredAppear: ViewModifier {
    let index: Int
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || !enabled ? 1 : 0)
            .offset(y: shown || !enabled || reduceMotion ? 0 : 14)
            .scaleEffect(shown || !enabled || reduceMotion ? 1 : 0.97, anchor: .bottom)
            .onAppear {
                guard enabled, !shown else { return }
                withAnimation(Motion.smooth.delay(Motion.stagger(index))) { shown = true }
            }
    }
}

// MARK: - Hover tilt (GES-5)

public extension View {
    /// Tilts a few degrees towards the cursor with a specular highlight and lift. Off under Reduce Motion.
    func hoverTilt(maxAngle: Double = 6, cornerRadius: CGFloat = Radius.poster, lift: CGFloat = 1.03) -> some View {
        modifier(HoverTilt(maxAngle: maxAngle, cornerRadius: cornerRadius, lift: lift))
    }
}

private struct HoverTilt: ViewModifier {
    let maxAngle: Double
    let cornerRadius: CGFloat
    let lift: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var point: CGPoint?    // normalized −1…1
    @State private var size: CGSize = .zero
    @State private var hovering = false

    func body(content: Content) -> some View {
        let tiltX = reduceMotion ? 0 : -(point?.y ?? 0) * maxAngle
        let tiltY = reduceMotion ? 0 : (point?.x ?? 0) * maxAngle
        content
            .overlay {
                if let point, !reduceMotion {
                    RadialGradient(colors: [.white.opacity(0.22), .clear],
                                   center: UnitPoint(x: (point.x + 1) / 2, y: (point.y + 1) / 2),
                                   startRadius: 0, endRadius: max(size.width, size.height) * 0.9)
                        .blendMode(.plusLighter)
                        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                        .allowsHitTesting(false)
                }
            }
            .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .scaleEffect(hovering && !reduceMotion ? lift : 1)
            .shadow(color: .black.opacity(hovering ? 0.34 : 0.16), radius: hovering ? 16 : 6, y: hovering ? 9 : 3)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let p):
                    if !hovering { withAnimation(Motion.snappy) { hovering = true } }
                    guard size.width > 0, size.height > 0 else { return }
                    let n = CGPoint(x: min(1, max(-1, p.x / size.width * 2 - 1)), y: min(1, max(-1, p.y / size.height * 2 - 1)))
                    withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.8)) { point = n }
                case .ended:
                    withAnimation(Motion.smooth) { hovering = false; point = nil }
                }
            }
    }
}

// MARK: - Haptics

public enum Haptics {
    /// Force Touch trackpad feedback for snap points (slider detents, size steps, drops).
    @MainActor public static func snap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
    @MainActor public static func levelChange() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}
