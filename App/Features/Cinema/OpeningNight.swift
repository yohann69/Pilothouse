import SwiftUI
import PilothouseKit
import PilothouseUI

/// "Opening Night": the first-launch sequence.
/// A projector beam opens in the dark, a wall of posters drifts in 3D, the name is written in light,
/// and entering flies the camera through the wall into the app.
struct OpeningNight: View {
    var finish: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var beam: CGFloat = 0        // 0 → 1: point → full-width line
    @State private var aperture: CGFloat = 0    // 0 → 1: line opens into the picture
    @State private var dolly: CGFloat = 0       // 0 → 1: wall settles
    @State private var drift = false
    @State private var letters = 0
    @State private var sweep: CGFloat = -0.3
    @State private var tagline = false
    @State private var ready = false
    @State private var leaving = false
    @State private var pulse = false

    private let name = Array("Pilothouse")

    /// Library artwork when there is some; otherwise generated "posters".
    private var posters: [[URL?]] {
        let lib = CinemaCatalog.library(app).map(\.posters).filter { $0.contains { $0 != nil } }
        return lib.isEmpty ? [] : Array(lib.shuffledStable(seed: "opening").prefix(60))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                wall(geo.size)
                    .mask {
                        // The projector aperture: a line of light that opens into the full frame.
                        Rectangle()
                            .frame(width: geo.size.width * max(0.002, beam),
                                   height: max(2, geo.size.height * aperture))
                            .blur(radius: aperture < 1 ? 12 : 0)
                    }
                    .brightness(letters > 0 ? -0.28 : 0)
                    .saturation(letters > 0 ? 0.75 : 1)
                    .animation(.easeInOut(duration: 1.6), value: letters > 0)
                    .opacity(leaving ? 0 : 1)
                    .scaleEffect(leaving ? 2.6 : 1)
                    .blur(radius: leaving ? 30 : 0)

                // The beam itself (bright line before the picture opens).
                Capsule()
                    .fill(LinearGradient(colors: [.clear, Cinema.ember, .white, Cinema.ember, .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * beam, height: 2)
                    .shadow(color: Cinema.ember, radius: 18)
                    .shadow(color: Cinema.ember.opacity(0.6), radius: 60)
                    .opacity(aperture > 0.08 ? 0 : 1)

                // Vignette pulls focus to the centre while the name appears.
                RadialGradient(colors: [.black.opacity(0.15), .black.opacity(0.92)], center: .center,
                               startRadius: geo.size.width * 0.12, endRadius: geo.size.width * 0.7)
                    .opacity(letters > 0 ? 1 : 0.35)
                    .animation(.easeInOut(duration: 1.6), value: letters > 0)
                    .allowsHitTesting(false)

                // Soft dark halo so the name and tagline read over any artwork.
                Ellipse()
                    .fill(.black.opacity(0.78))
                    .frame(width: min(geo.size.width * 0.72, 980), height: 360)
                    .blur(radius: 70)
                    .opacity(letters > 0 && !leaving ? 1 : 0)
                    .animation(.easeInOut(duration: 1.2), value: letters > 0)
                    .allowsHitTesting(false)

                VStack(spacing: 22) {
                    wordmark
                    Text("Every movie. Every show. Beautifully yours.")
                        .font(.system(size: 19, weight: .regular, design: .serif)).italic()
                        .foregroundStyle(Cinema.paper.opacity(0.8))
                        .opacity(tagline ? 1 : 0)
                        .offset(y: tagline ? 0 : 10)
                        .blur(radius: tagline ? 0 : 6)
                    Button(action: enter) {
                        HStack(spacing: 10) {
                            Text("Enter")
                            Image(systemName: "arrow.right")
                        }
                    }
                    .buttonStyle(CinemaPrimaryButton())
                    .keyboardShortcut(.defaultAction)
                    .scaleEffect(pulse ? 1.04 : 1)
                    .shadow(color: Cinema.ember.opacity(pulse ? 0.55 : 0.15), radius: pulse ? 30 : 12)
                    .opacity(ready ? 1 : 0)
                    .offset(y: ready ? 0 : 14)
                    .padding(.top, 18)
                }
                .scaleEffect(leaving ? 1.35 : 1)
                .opacity(leaving ? 0 : 1)
                .blur(radius: leaving ? 14 : 0)

                VStack {
                    HStack {
                        Spacer()
                        Button("Skip", action: enter)
                            .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(Cinema.faint)
                            .keyboardShortcut(.cancelAction)
                            .padding(26)
                    }
                    Spacer()
                }
                .opacity(leaving || ready ? 0 : 1)
            }
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .task { await play() }
    }

    // MARK: Pieces

    private func wall(_ size: CGSize) -> some View {
        let rows = 5, perRow = 12
        let cardW = max(120, size.width / 9), cardH = cardW * 1.5
        return VStack(spacing: 18) {
            ForEach(0..<rows, id: \.self) { r in
                HStack(spacing: 18) {
                    ForEach(0..<perRow, id: \.self) { c in
                        let i = r * perRow + c
                        poster(i).frame(width: cardW, height: cardH).clipShape(.rect(cornerRadius: 10))
                            .opacity(0.25 + 0.75 * dolly)
                    }
                }
                // Alternate rows drift in opposite directions, like a slow camera pan.
                .offset(x: (r.isMultiple(of: 2) ? -1 : 1) * (drift ? cardW * 1.6 : 0) + (r.isMultiple(of: 2) ? 0 : cardW / 2))
            }
        }
        .frame(width: size.width * 1.9, height: size.height * 1.9)
        .rotation3DEffect(.degrees(22), axis: (x: 1, y: 0, z: 0), anchor: .center, perspective: 0.6)
        .rotationEffect(.degrees(-9))
        .scaleEffect(1.45 - 0.35 * dolly)
        .blur(radius: 10 * (1 - dolly))
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @ViewBuilder
    private func poster(_ i: Int) -> some View {
        if !posters.isEmpty {
            RemoteImage(posters[i % posters.count], pixelWidth: 300) { GeneratedArtwork(title: "\(i)") }
        } else {
            GeneratedArtwork(title: Self.sampleTitles[i % Self.sampleTitles.count], symbol: ["film", "tv", "sparkles", "popcorn", "music.note"][i % 5])
        }
    }

    private var wordmark: some View {
        HStack(spacing: 0) {
            ForEach(name.indices, id: \.self) { i in
                Text(String(name[i]))
                    .font(.system(size: 92, weight: .bold, design: .serif))
                    .foregroundStyle(Cinema.paper)
                    .opacity(i < letters ? 1 : 0)
                    .offset(y: i < letters ? 0 : 22)
                    .blur(radius: i < letters ? 0 : 10)
            }
        }
        .tracking(letters >= name.count ? -1 : 8)
        .overlay {
            // A glint of light travelling across the letters.
            GeometryReader { g in
                LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.25)
                    .offset(x: g.size.width * sweep)
                    .blendMode(.plusLighter)
            }
            .mask {
                HStack(spacing: 0) {
                    ForEach(name.indices, id: \.self) { i in Text(String(name[i])).font(.system(size: 92, weight: .bold, design: .serif)) }
                }
                .tracking(letters >= name.count ? -1 : 8)
            }
            .allowsHitTesting(false)
        }
        .shadow(color: Cinema.ember.opacity(0.35), radius: 40)
    }

    // MARK: Timeline

    private func play() async {
        if reduceMotion {
            beam = 1; aperture = 1; dolly = 1; letters = name.count
            withAnimation(.easeInOut(duration: 0.6)) { tagline = true; ready = true }
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        withAnimation(.easeOut(duration: 0.9)) { beam = 1 }
        try? await Task.sleep(for: .milliseconds(900))
        withAnimation(.spring(response: 1.1, dampingFraction: 0.85)) { aperture = 1 }
        withAnimation(.easeOut(duration: 2.4)) { dolly = 1 }
        withAnimation(.linear(duration: 40).repeatForever(autoreverses: true)) { drift = true }
        try? await Task.sleep(for: .milliseconds(1500))
        for i in 1...name.count {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.75)) { letters = i }
            try? await Task.sleep(for: .milliseconds(70))
        }
        withAnimation(.easeInOut(duration: 1.3)) { sweep = 1.1 }
        try? await Task.sleep(for: .milliseconds(700))
        withAnimation(.easeOut(duration: 1.0)) { tagline = true }
        try? await Task.sleep(for: .milliseconds(700))
        withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) { ready = true }
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
    }

    private func enter() {
        guard !leaving else { return }
        withAnimation(.easeIn(duration: reduceMotion ? 0.3 : 0.85)) { leaving = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.3 : 0.8)) { finish() }
    }

    private static let sampleTitles = ["Northern Lights", "The Long Night", "Paper Moon", "Saltwater", "Atlas", "Midnight Diner",
                                       "Glasshouse", "Wildflowers", "Static", "Harbour", "Golden Hour", "The Quiet Year",
                                       "Velvet", "Overland", "Echoes", "Firefly", "Low Tide", "Neon", "Orchard", "Kingfisher"]
}

/// Shows Opening Night once (and on demand from the Help menu), above everything.
struct OpeningNightHost: ViewModifier {
    @AppStorage("cinema.openingNightSeen") private var seen = false
    @State private var showing = false
    func body(content: Content) -> some View {
        content
            .overlay {
                if showing {
                    OpeningNight { withAnimation(.easeOut(duration: 0.5)) { showing = false }; seen = true }
                        .transition(.opacity)
                        .zIndex(100)
                }
            }
            .onAppear { if !seen { showing = true } }
            .onReceive(NotificationCenter.default.publisher(for: .replayOpeningNight)) { _ in withAnimation { showing = true } }
    }
}

extension Notification.Name { static let replayOpeningNight = Notification.Name("PilothouseReplayOpeningNight") }

extension View {
    func openingNight() -> some View { modifier(OpeningNightHost()) }
}
