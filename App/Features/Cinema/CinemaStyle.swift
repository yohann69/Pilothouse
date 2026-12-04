import SwiftUI
import PilothouseUI

/// The Library ("Cinema") design language: dark, full-bleed artwork, editorial serif titles,
/// warm light, slow camera moves. Deliberately different from Manage mode (no glass, no jargon).
enum Cinema {
    // MARK: Palette
    static let ink = Color(red: 0.035, green: 0.035, blue: 0.045)          // page background
    static let paper = Color(red: 0.96, green: 0.94, blue: 0.90)            // primary text (warm white)
    static let mist = Color(red: 0.96, green: 0.94, blue: 0.90).opacity(0.62)
    static let faint = Color(red: 0.96, green: 0.94, blue: 0.90).opacity(0.38)
    static let ember = Color(red: 1.0, green: 0.62, blue: 0.32)            // warm accent (projector light)

    // MARK: Type
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .serif) }
    static func headline(_ size: CGFloat = 22) -> Font { .system(size: size, weight: .semibold, design: .serif) }
    static let body = Font.system(size: 15, weight: .regular)
    static let meta = Font.system(size: 13, weight: .medium)
    static let eyebrow = Font.system(size: 11, weight: .bold).width(.expanded)

    // MARK: Motion
    static let glide = Animation.spring(response: 0.7, dampingFraction: 0.86)
    static let reveal = Animation.spring(response: 0.9, dampingFraction: 0.9)
    static let crossfade = Animation.easeInOut(duration: 1.1)
}

/// Primary call to action: a warm white pill ("Play", "Watch Trailer").
struct CinemaPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Cinema.ink)
            .padding(.horizontal, 26).padding(.vertical, 12)
            .background(Cinema.paper, in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Secondary action: smoked translucent pill.
struct CinemaSecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Cinema.paper)
            .padding(.horizontal, 22).padding(.vertical, 12)
            .background(.white.opacity(configuration.isPressed ? 0.26 : 0.16), in: .capsule)
            .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Round icon button (sound, close, add).
struct CinemaIconButton: ButtonStyle {
    var size: CGFloat = 40
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(Cinema.paper)
            .frame(width: size, height: size)
            .background(.black.opacity(configuration.isPressed ? 0.6 : 0.4), in: .circle)
            .overlay(Circle().strokeBorder(.white.opacity(0.22)))
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
    }
}

/// Soft colored light behind content, tinted by the current artwork.
struct AmbientGlow: View {
    var color: Color
    var body: some View {
        ZStack {
            Cinema.ink
            RadialGradient(colors: [color.opacity(0.42), .clear], center: .init(x: 0.25, y: 0.0), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [color.opacity(0.18), .clear], center: .init(x: 0.9, y: 0.6), startRadius: 0, endRadius: 700)
        }
        .animation(Cinema.crossfade, value: color)
        .ignoresSafeArea()
    }
}

/// Slow "Ken Burns" drift for still artwork.
struct KenBurns: ViewModifier {
    var active: Bool
    @State private var phase = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .scaleEffect(phase && !reduceMotion ? 1.12 : 1.02, anchor: .init(x: 0.62, y: 0.38))
            .offset(x: phase && !reduceMotion ? -18 : 0)
            .onAppear {
                guard active else { return }
                withAnimation(.easeInOut(duration: 22).repeatForever(autoreverses: true)) { phase = true }
            }
    }
}

extension View {
    func kenBurns(_ active: Bool = true) -> some View { modifier(KenBurns(active: active)) }
}

/// Mask that fades the bottom and left of a backdrop into the page.
struct BackdropFade: View {
    var body: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: Cinema.ink.opacity(0.75), location: 0.78), .init(color: Cinema.ink, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(stops: [.init(color: Cinema.ink.opacity(0.85), location: 0), .init(color: .clear, location: 0.6)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .allowsHitTesting(false)
    }
}

/// Plain button that sinks slightly when pressed and lifts on hover.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PressableBody(configuration: configuration) }
    private struct PressableBody: View {
        let configuration: ButtonStyle.Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.95 : hover ? 1.05 : 1)
                .brightness(hover ? 0.06 : 0)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hover)
                .onHover { hover = $0 }
        }
    }
}

/// A page sliding sideways while fading, with a touch of depth (used for tab changes).
struct SlideFade: ViewModifier {
    var dx: CGFloat = 0
    var scale: CGFloat = 1
    func body(content: Content) -> some View {
        content
            .offset(x: dx)
            .scaleEffect(scale)
            .opacity(dx == 0 ? 1 : 0)
            .blur(radius: dx == 0 ? 0 : 6)
    }
}

/// Pages pushed on a stack rise into place instead of appearing at once.
struct PageEntrance: ViewModifier {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 22)
            .scaleEffect(shown || reduceMotion ? 1 : 0.985, anchor: .top)
            .onAppear { withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.86)) { shown = true } }
    }
}

extension View {
    func pageEntrance() -> some View { modifier(PageEntrance()) }
}

/// Sections ease into view as they scroll in from the bottom of the window (and ease out at the top).
struct ScrollReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        if reduceMotion { content } else {
            content.scrollTransition(.interactive(timingCurve: .easeOut), axis: .vertical) { view, phase in
                view
                    .opacity(phase.isIdentity ? 1 : 0.35)
                    .offset(y: phase.value > 0 ? phase.value * 36 : 0)
                    .scaleEffect(phase.isIdentity ? 1 : 0.985, anchor: .top)
            }
        }
    }
}

extension View {
    func scrollReveal() -> some View { modifier(ScrollReveal()) }
}
