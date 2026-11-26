import SwiftUI

// MARK: - Spacing (4-pt grid)

public enum Space {
    public static let xxxs: CGFloat = 2
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 8
    public static let s: CGFloat = 12
    public static let m: CGFloat = 16
    public static let l: CGFloat = 20
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
    public static let xxxl: CGFloat = 40
    public static let huge: CGFloat = 56
    public static let giant: CGFloat = 72
}

// MARK: - Radii (concentric: inner = outer − padding)

public enum Radius {
    public static let chip: CGFloat = 6
    public static let thumbnail: CGFloat = 10
    public static let poster: CGFloat = 14
    public static let card: CGFloat = 20
    public static let hero: CGFloat = 28

    /// Radius for a shape nested inside `outer` with `padding` between them.
    public static func concentric(outer: CGFloat, padding: CGFloat) -> CGFloat { max(0, outer - padding) }
}

// MARK: - Typography

public enum TextStyle {
    public static let largeTitle = Font.system(size: 34, weight: .bold).width(.standard)
    public static let title = Font.system(size: 28, weight: .bold)
    public static let title2 = Font.system(size: 22, weight: .semibold)
    public static let headline = Font.system(size: 17, weight: .semibold)
    public static let body = Font.system(size: 15)
    public static let callout = Font.system(size: 14)
    public static let caption = Font.system(size: 12)
    public static let caption2 = Font.system(size: 11)
    /// For speeds, sizes, times and counts.
    public static func numeric(_ base: Font = .system(size: 13)) -> Font { base.monospacedDigit() }
}

// MARK: - Motion

public enum Motion {
    /// Toggles, chips, selection.
    public static let snappy = Animation.spring(response: 0.3, dampingFraction: 0.85)
    /// Layout changes, inspectors, sheets.
    public static let smooth = Animation.spring(response: 0.45, dampingFraction: 1.0)
    /// Hero transitions, poster → page, mode switch.
    public static let bold = Animation.spring(response: 0.55, dampingFraction: 0.78)
    /// Fades, cross-fades, image reveals.
    public static let gentle = Animation.easeOut(duration: 0.25)
    /// Image cross-fade on load.
    public static let reveal = Animation.easeOut(duration: 0.18)

    /// Stagger delay for the `index`-th item of a group (18 ms each, capped at 240 ms).
    public static func stagger(_ index: Int) -> Double { min(Double(index) * 0.018, 0.24) }

    /// Returns `animation`, or a plain cross-fade when Reduce Motion is on.
    public static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : animation
    }
}

// MARK: - Elevation

public enum Elevation {
    case flat, raised, floating
}

public extension View {
    /// Raised cards: soft shadow plus a 1-pt inner highlight.
    @ViewBuilder func elevation(_ level: Elevation, radius: CGFloat = Radius.card) -> some View {
        switch level {
        case .flat: self
        case .raised:
            self
                .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1) }
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        case .floating:
            self.shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        }
    }
}

// MARK: - Width classes (adaptive layout)

public enum WidthClass: Int, Comparable, Sendable {
    case compact, regular, wide, extraWide

    public init(width: CGFloat) {
        switch width {
        case ..<760: self = .compact
        case ..<1200: self = .regular
        case ..<1800: self = .wide
        default: self = .extraWide
        }
    }

    public static func < (a: WidthClass, b: WidthClass) -> Bool { a.rawValue < b.rawValue }
}

private struct WidthClassKey: EnvironmentKey {
    static let defaultValue: WidthClass = .regular
}

public extension EnvironmentValues {
    /// The content-area width class, published by `.publishesWidthClass()`.
    var widthClass: WidthClass {
        get { self[WidthClassKey.self] }
        set { self[WidthClassKey.self] = newValue }
    }
}

public extension View {
    /// Measures the view's width and publishes its `WidthClass` to descendants.
    func publishesWidthClass() -> some View { modifier(WidthClassPublisher()) }
}

private struct WidthClassPublisher: ViewModifier {
    @State private var cls: WidthClass = .regular
    func body(content: Content) -> some View {
        content
            .environment(\.widthClass, cls)
            .onGeometryChange(for: WidthClass.self) { WidthClass(width: $0.size.width) } action: { cls = $0 }
    }
}

// MARK: - Grid sizing

public enum GridMetrics {
    /// Column count and exact item width so a row fills `available` with no ragged gap.
    public static func fill(available: CGFloat, target: CGFloat, spacing: CGFloat, minimumColumns: Int = 2) -> (columns: Int, width: CGFloat) {
        guard available > 0, target > 0 else { return (minimumColumns, target) }
        let cols = max(minimumColumns, Int(((available + spacing) / (target + spacing)).rounded()))
        let width = floor((available - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        return (cols, max(40, width))
    }
}
