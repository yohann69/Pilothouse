import SwiftUI

// MARK: - PosterCard

/// The library's poster: artwork with badges, progress, hover tilt, focus ring and a designed
/// fallback when artwork is missing. All sizes come from the caller so grids can fill rows exactly.
public struct PosterCard<Badge: View>: View {
    public enum Shape: Sendable { case poster, landscape, square, circle
        var aspect: CGFloat { switch self { case .poster: 1.5; case .landscape: 0.5625; case .square, .circle: 1 } }
    }

    let urls: [URL?]
    let title: String
    let subtitle: String?
    let width: CGFloat
    var shape: Shape = .poster
    var symbol: String = "film"
    var progress: Double? = nil
    var progressTint: Color = .accentColor
    var dimmed = false
    var selected = false
    var showsTitle = true
    @ViewBuilder var badge: () -> Badge

    @FocusState private var focused: Bool

    public init(urls: [URL?], title: String, subtitle: String? = nil, width: CGFloat, shape: Shape = .poster,
                symbol: String = "film", progress: Double? = nil, progressTint: Color = .accentColor,
                dimmed: Bool = false, selected: Bool = false, showsTitle: Bool = true,
                @ViewBuilder badge: @escaping () -> Badge) {
        self.urls = urls; self.title = title; self.subtitle = subtitle; self.width = width; self.shape = shape
        self.symbol = symbol; self.progress = progress; self.progressTint = progressTint; self.dimmed = dimmed
        self.selected = selected; self.showsTitle = showsTitle; self.badge = badge
    }

    private var radius: CGFloat { shape == .circle ? width / 2 : (shape == .landscape ? Radius.thumbnail : Radius.poster) }

    public var body: some View {
        VStack(alignment: shape == .circle ? .center : .leading, spacing: Space.xs) {
            RemoteImage(urls, pixelWidth: Int(width * 2), symbol: symbol, title: title)
                .frame(width: width, height: width * shape.aspect)
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.black.opacity(0.45))
                                Rectangle().fill(progressTint).frame(width: geo.size.width * min(1, progress))
                            }
                        }
                        .frame(height: 4)
                        .animation(Motion.smooth, value: progress)
                    }
                }
                .clipShape(.rect(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .topTrailing) { badge().padding(Space.xs) }
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : .white.opacity(0.08), lineWidth: selected ? 3 : 1)
                }
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 2)
                            .padding(-4)
                    }
                }
                .saturation(dimmed ? 0.3 : 1)
                .opacity(dimmed ? 0.6 : 1)
                .hoverTilt(cornerRadius: radius)
            if showsTitle {
                VStack(alignment: shape == .circle ? .center : .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.medium)).lineLimit(1)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(width: width, alignment: shape == .circle ? .center : .leading)
            }
        }
        .frame(width: width)
        .contentShape(.rect)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text([title, subtitle].compactMap { $0 }.joined(separator: ", ")))
    }
}

public extension PosterCard where Badge == EmptyView {
    init(urls: [URL?], title: String, subtitle: String? = nil, width: CGFloat, shape: Shape = .poster,
         symbol: String = "film", progress: Double? = nil, progressTint: Color = .accentColor,
         dimmed: Bool = false, selected: Bool = false, showsTitle: Bool = true) {
        self.init(urls: urls, title: title, subtitle: subtitle, width: width, shape: shape, symbol: symbol,
                  progress: progress, progressTint: progressTint, dimmed: dimmed, selected: selected, showsTitle: showsTitle) { EmptyView() }
    }
}

// MARK: - GlassChip

/// Filter / toggle chip on Liquid Glass. Selected chips are tinted.
public struct GlassChip: View {
    let title: String
    let symbol: String?
    let selected: Bool
    let action: () -> Void

    public init(_ title: String, symbol: String? = nil, selected: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.selected = selected; self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xxs) {
                if let symbol { Image(systemName: symbol).imageScale(.small) }
                Text(LocalizedStringKey(title)).lineLimit(1)
            }
            .font(.callout.weight(selected ? .semibold : .regular))
            .padding(.horizontal, Space.s)
            .padding(.vertical, 5)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(selected ? .regular.tint(.accentColor.opacity(0.35)).interactive() : .regular.interactive(), in: .capsule)
        .animation(Motion.snappy, value: selected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { action() }
    }
}

// MARK: - ProgressRing

public struct ProgressRing: View {
    let value: Double
    var tint: Color = .accentColor
    var lineWidth: CGFloat = 3
    var showsLabel = false

    public init(value: Double, tint: Color = .accentColor, lineWidth: CGFloat = 3, showsLabel: Bool = false) {
        self.value = value; self.tint = tint; self.lineWidth = lineWidth; self.showsLabel = showsLabel
    }

    public var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, value)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if showsLabel {
                Text("\(Int((value * 100).rounded(.down)))")
                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText())
            }
        }
        .animation(Motion.smooth, value: value)
        .accessibilityElement()
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(Text("\(Int(value * 100)) percent"))
    }
}

// MARK: - Quality badges

/// 4K / HDR / DV / Atmos style badges, rendered small and crisp on glass.
public struct QualityBadges: View {
    let labels: [String]
    public init(_ labels: [String]) { self.labels = labels.filter { !$0.isEmpty } }

    public var body: some View {
        HStack(spacing: Space.xxs) {
            ForEach(labels, id: \.self) { l in
                Text(l)
                    .font(.system(size: 9.5, weight: .heavy))
                    .tracking(0.3)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .foregroundStyle(.primary)
                    .glassEffect(.regular, in: .rect(cornerRadius: 4))
            }
        }
    }
}

// MARK: - Section header

public struct RowHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    public init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Text(LocalizedStringKey(title)).font(TextStyle.title2)
            if let subtitle { Text(LocalizedStringKey(subtitle)).font(.subheadline).foregroundStyle(.secondary) }
            Spacer(minLength: Space.xs)
            trailing()
        }
        .accessibilityAddTraits(.isHeader)
    }
}

public extension RowHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) { self.init(title, subtitle: subtitle) { EmptyView() } }
}
