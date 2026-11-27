import SwiftUI
import AVFoundation
import AVKit
import PilothouseKit
import PilothouseUI

/// The player window: video, auto-hiding Liquid Glass controls, subtitles, skip/up-next, stats.
struct PlayerWindow: View {
    @State var request: PlaybackRequest
    @State private var controller: PlayerController?
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let controller { PlayerView(controller: controller, close: close).id(controller.request) }
            else { Color.black }
        }
        .frame(minWidth: 640, minHeight: 360)
        .background(.black)
        .task(id: request) {
            controller?.stop()
            let c = PlayerController(request: request)
            c.onPlayNext = { next in request = next }
            controller = c
            await c.start()
        }
        .onDisappear { controller?.stop() }
    }

    private func close() {
        controller?.stop()
        dismissWindow(id: "player")
    }
}

struct PlayerView: View {
    @Bindable var controller: PlayerController
    var close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showStats = false
    @State private var hoverTime: TimeInterval?
    @State private var hoverX: CGFloat = 0
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var pip: AVPictureInPictureController?
    @State private var showSubtitleStyle = false
    @State private var flash: String?
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let engine = controller.mpv {
                    MPVSurface(engine: engine)
                        .ignoresSafeArea()
                        .onTapGesture(count: 2) { toggleFullScreen() }
                        .onTapGesture { controller.togglePlay(); flashIcon(controller.isPlaying ? "pause.fill" : "play.fill") }
                } else {
                PlayerLayerView(player: controller.player, fill: controller.fillScreen) { layer in
                    if pip == nil, AVPictureInPictureController.isPictureInPictureSupported() {
                        pip = AVPictureInPictureController(playerLayer: layer)
                    }
                }
                .ignoresSafeArea()
                .onTapGesture(count: 2) { toggleFullScreen() }
                .onTapGesture { controller.togglePlay(); flashIcon(controller.isPlaying ? "pause.fill" : "play.fill") }
                }

                subtitles(in: geo.size)

                if controller.isLoading || controller.isBuffering {
                    ProgressView().controlSize(.large).tint(.white)
                        .padding(Space.l).glassEffect(.clear, in: .circle)
                }
                if let e = controller.error {
                    ContentUnavailableView("Can't Play", systemImage: "exclamationmark.triangle", description: Text(e))
                        .foregroundStyle(.white)
                }
                if let f = flash {
                    Image(systemName: f).font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                        .padding(Space.xl).glassEffect(.clear, in: .circle)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }

                VStack(spacing: 0) {
                    if controlsVisible { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
                    Spacer()
                    HStack(alignment: .bottom) {
                        if showStats { statsPanel.transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottomLeading))) }
                        Spacer()
                        skipButton
                        upNextCard
                    }
                    .padding(.horizontal, Space.xl)
                    .padding(.bottom, Space.s)
                    if controlsVisible { controlBar(width: geo.size.width).transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.smooth, value: controlsVisible)
            }
            .onContinuousHover { phase in
                if case .active = phase { revealControls() }
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true; revealControls() }
        .onKeyPress(phases: .down) { press in handle(press) }
        .navigationTitle(controller.item?.title ?? "Pilothouse")
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSubtitleStyle) { SubtitleStyleSheet(style: $controller.style) }
    }

    // MARK: Subtitles

    @ViewBuilder
    private func subtitles(in size: CGSize) -> some View {
        if !controller.visibleCues.isEmpty {
            let fontSize = max(16, size.height * 0.045 * controller.style.size)
            VStack(spacing: 2) {
                ForEach(Array(controller.visibleCues.enumerated()), id: \.offset) { _, cue in
                    Text(cue.text)
                        .font(.system(size: fontSize, weight: .semibold))
                        .italic(cue.italic)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(controller.style.color == "yellow" ? Color.yellow : .white)
                        .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
                        .padding(.horizontal, controller.style.background ? 10 : 0)
                        .padding(.vertical, controller.style.background ? 3 : 0)
                        .background(controller.style.background ? AnyShapeStyle(.black.opacity(0.55)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                }
            }
            .frame(maxWidth: size.width * 0.85)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, size.height * controller.style.bottomInset + (controlsVisible ? 90 : 0))
            .animation(Motion.smooth, value: controlsVisible)
            .allowsHitTesting(false)
            .accessibilityLabel(Text(controller.visibleCues.map(\.text).joined(separator: " ")))
        }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: Space.s) {
            Button(action: close) { Image(systemName: "xmark").font(.headline) }
                .buttonStyle(.glass).help("Close (Esc)")
            VStack(alignment: .leading, spacing: 1) {
                if let show = controller.item?.grandparentTitle {
                    Text(show).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                }
                Text([controller.item?.episodeCode, controller.item?.title].compactMap { $0 }.joined(separator: " · "))
                    .font(.headline).foregroundStyle(.white).lineLimit(1)
            }
            Spacer()
            if let path = controller.plan?.path {
                Text(path.badge.uppercased())
                    .font(.caption2.weight(.heavy)).tracking(0.6).foregroundStyle(.white)
                    .padding(.horizontal, Space.xs).padding(.vertical, 4)
                    .glassEffect(.clear, in: .capsule)
                    .help(controller.plan?.reasons.joined(separator: "\n") ?? "")
            }
        }
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.l)
        .background(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    private func controlBar(width: CGFloat) -> some View {
        VStack(spacing: Space.xs) {
            timeline
            GlassEffectContainer(spacing: Space.xs) {
                HStack(spacing: Space.s) {
                    Button { controller.skip(-10) } label: { Image(systemName: "gobackward.10") }.help("Back 10 s (←)")
                    Button { controller.togglePlay() } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2).frame(width: 28)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .help("Play/Pause (Space)")
                    Button { controller.skip(10) } label: { Image(systemName: "goforward.10") }.help("Forward 10 s (→)")
                    if controller.nextEpisode != nil {
                        Button { controller.playNext() } label: { Image(systemName: "forward.end.fill") }.help("Next episode (N)")
                    }
                    Text("\(Fmt.clock(controller.position)) / \(Fmt.clock(controller.duration))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                    Spacer(minLength: Space.xs)
                    if width > 720 { volumeSlider }
                    trackMenus
                    Menu {
                        Picker("Speed", selection: Binding(get: { controller.rate }, set: { controller.setRate($0) })) {
                            ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] as [Float], id: \.self) { r in Text(r == 1 ? "Normal" : String(format: "%g×", r)).tag(r) }
                        }
                        .pickerStyle(.inline)
                    } label: { Image(systemName: "gauge.with.dots.needle.50percent").accessibilityLabel("Playback Speed") }
                        .menuIndicator(.hidden).fixedSize().help("Playback speed")
                    Button { withAnimation(Motion.snappy) { showStats.toggle() } } label: { Image(systemName: "info.circle").accessibilityLabel("Playback Details") }.help("Stats for nerds (I)")
                    Button { controller.fillScreen.toggle() } label: { Image(systemName: controller.fillScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").accessibilityLabel(controller.fillScreen ? "Fit to Window" : "Fill Window") }
                        .help(controller.fillScreen ? "Fit" : "Fill")
                    // Picture in Picture and AirPlay belong to Apple's player; the lossless engine draws itself.
                    if pip != nil, controller.mpv == nil {
                        Button { togglePiP() } label: { Image(systemName: "pip.enter").accessibilityLabel("Picture in Picture") }.help("Picture in Picture (P)")
                    }
                    if controller.mpv == nil { AirPlayButton().frame(width: 26, height: 22).help("AirPlay") }
                    Button { toggleFullScreen() } label: { Image(systemName: "arrow.up.backward.and.arrow.down.forward").accessibilityLabel("Full Screen") }.help("Full Screen (F)")
                }
                .buttonStyle(.plain)
                .font(.title3)
                .foregroundStyle(.white)
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
                .glassEffect(.clear, in: .capsule)
            }
        }
        .padding(.horizontal, Space.xl)
        .padding(.bottom, Space.l)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    private var volumeSlider: some View {
        HStack(spacing: 4) {
            Image(systemName: controller.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.callout)
            Slider(value: Binding(get: { Double(controller.volume) }, set: { controller.volume = Float($0) }), in: 0...1).frame(width: 90)
        }
    }

    @ViewBuilder
    private var trackMenus: some View {
        if let part = controller.part {
            Menu {
                if (controller.item?.media.count ?? 0) > 1, let media = controller.item?.media {
                    SwiftUI.Section("Version") {
                        ForEach(media.indices, id: \.self) { i in
                            Button { controller.selectVersion(i) } label: {
                                checkLabel([media[i].name, media[i].resolutionLabel, media[i].dynamicRange == .sdr ? nil : media[i].dynamicRange.label].compactMap { $0 }.joined(separator: " · "), i == controller.mediaIndex)
                            }
                        }
                    }
                }
                SwiftUI.Section("Audio") {
                    ForEach(part.audio) { a in
                        Button { controller.selectAudio(a) } label: { checkLabel(a.displayTitle, a.id == controller.audio?.id) }
                    }
                }
            } label: { Image(systemName: "waveform").accessibilityLabel("Audio Track") }
                .menuIndicator(.hidden).fixedSize().help("Audio (A)")
            Menu {
                Button { controller.selectSubtitle(nil) } label: { checkLabel("Off", controller.subtitle == nil) }
                ForEach(part.subtitles) { s in
                    Button { controller.selectSubtitle(s) } label: {
                        checkLabel(s.displayTitle + (s.isForced ? " · Forced" : "") + (s.isHearingImpaired ? " · SDH" : ""), s.id == controller.subtitle?.id)
                    }
                }
                Divider()
                Menu("Timing: \(controller.subtitleOffset == 0 ? "in sync" : String(format: "%+.2f s", controller.subtitleOffset))") {
                    Button("Earlier 100 ms (G)") { controller.subtitleOffset -= 0.1 }
                    Button("Later 100 ms (H)") { controller.subtitleOffset += 0.1 }
                    Button("Reset") { controller.subtitleOffset = 0 }
                }
                Button("Subtitle Style…") { showSubtitleStyle = true }
            } label: { Image(systemName: controller.subtitle == nil ? "captions.bubble" : "captions.bubble.fill").accessibilityLabel("Subtitles") }
                .menuIndicator(.hidden).fixedSize().help("Subtitles (S)")
        }
    }

    private func checkLabel(_ title: String, _ on: Bool) -> some View {
        if on { return AnyView(Label(title, systemImage: "checkmark")) }
        return AnyView(Text(title))
    }

    // MARK: Timeline with chapters, markers and thumbnail preview

    private var timeline: some View {
        GeometryReader { geo in
            let d = max(1, controller.duration)
            let value = scrubbing ? scrubValue : controller.position
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22)).frame(height: 5)
                // Markers (intro / credits) as subtle bands
                ForEach(Array((controller.item?.markers ?? []).enumerated()), id: \.offset) { _, m in
                    Capsule().fill(.white.opacity(0.18))
                        .frame(width: max(2, geo.size.width * (m.end - m.start) / d), height: 5)
                        .offset(x: geo.size.width * m.start / d)
                }
                Capsule().fill(.white).frame(width: max(0, geo.size.width * value / d), height: 5)
                // Chapter ticks
                ForEach(Array((controller.item?.chapters ?? []).dropFirst().enumerated()), id: \.offset) { _, c in
                    Rectangle().fill(.black.opacity(0.5)).frame(width: 2, height: 5).offset(x: geo.size.width * c.start / d)
                }
                Circle().fill(.white).frame(width: scrubbing ? 16 : 12, height: scrubbing ? 16 : 12)
                    .shadow(radius: 3)
                    .offset(x: max(0, geo.size.width * value / d - 6))
                if let t = hoverTime {
                    preview(at: t)
                        .offset(x: min(max(0, hoverX - 90), geo.size.width - 180), y: -82)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 18)
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hoverX = p.x; hoverTime = Double(p.x / geo.size.width) * d
                case .ended: hoverTime = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    scrubbing = true
                    scrubValue = max(0, min(d, Double(v.location.x / geo.size.width) * d))
                    hoverX = v.location.x; hoverTime = scrubValue
                }
                .onEnded { _ in
                    controller.seek(to: scrubValue)
                    scrubbing = false
                    hoverTime = nil
                })
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityLabel(Text("Timeline"))
        .accessibilityValue(Text("\(Fmt.clock(controller.position)) of \(Fmt.clock(controller.duration))"))
        .accessibilityAdjustableAction { dir in controller.skip(dir == .increment ? 10 : -10) }
    }

    private func preview(at t: TimeInterval) -> some View {
        VStack(spacing: 4) {
            if let img = controller.thumbnail(at: t) {
                Image(nsImage: img).resizable().aspectRatio(16 / 9, contentMode: .fill)
                    .frame(width: 180, height: 101).clipShape(.rect(cornerRadius: 8))
            }
            Text(chapterTitle(at: t).map { "\($0) · " } ?? "").font(.caption2) + Text(Fmt.clock(t)).font(.caption.monospacedDigit().weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(6)
        .glassEffect(.clear, in: .rect(cornerRadius: 12))
    }

    private func chapterTitle(at t: TimeInterval) -> String? {
        controller.item?.chapters.last { $0.start <= t }?.title
    }

    // MARK: Skip / Up next

    @ViewBuilder
    private var skipButton: some View {
        if let m = controller.activeMarker, controller.upNextCountdown == nil {
            Button { controller.skipMarker() } label: {
                Label(m.type == .intro ? "Skip Intro" : m.type == .credits ? (controller.nextEpisode != nil ? "Next Episode" : "Skip Credits") : "Skip", systemImage: "forward.fill")
                    .font(.headline).padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .transition(.move(edge: .trailing).combined(with: .opacity))
            .keyboardShortcut("k", modifiers: [])
        }
    }

    @ViewBuilder
    private var upNextCard: some View {
        if let next = controller.nextEpisode, let c = controller.upNextCountdown, let store = controller.store {
            HStack(spacing: Space.s) {
                ZStack {
                    RemoteImage(store.still(next, width: 400), pixelWidth: 400, symbol: "tv", title: next.title)
                        .frame(width: 160, height: 90).clipShape(.rect(cornerRadius: 8))
                    ProgressRing(value: Double(10 - c) / 10, tint: .white, lineWidth: 3)
                        .frame(width: 34, height: 34)
                        .overlay { Image(systemName: "play.fill").font(.caption).foregroundStyle(.white) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("UP NEXT IN \(c)").font(.caption2.weight(.heavy)).tracking(0.8).foregroundStyle(.white.opacity(0.7))
                    Text([next.episodeCode, next.title].compactMap { $0 }.joined(separator: " · ")).font(.headline).foregroundStyle(.white).lineLimit(2)
                    HStack {
                        Button("Play Now") { controller.playNext() }.buttonStyle(.glassProminent)
                        Button("Cancel") { controller.cancelUpNext() }.buttonStyle(.glass)
                    }
                    .controlSize(.small)
                }
                .frame(width: 220, alignment: .leading)
            }
            .padding(Space.s)
            .glassEffect(.clear, in: .rect(cornerRadius: Radius.card))
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private var statsPanel: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(controller.stats.sorted { $0.key < $1.key }, id: \.key) { k, v in
                HStack(alignment: .top) {
                    Text(k).foregroundStyle(.white.opacity(0.6)).frame(width: 110, alignment: .leading)
                    Text(v).foregroundStyle(.white)
                }
            }
            if let reasons = controller.plan?.reasons, !reasons.isEmpty {
                Divider().overlay(.white.opacity(0.2))
                ForEach(reasons, id: \.self) { Text("• \($0)").foregroundStyle(.white.opacity(0.75)) }
            }
        }
        .font(.caption.monospaced())
        .padding(Space.s)
        .frame(width: 360, alignment: .leading)
        .glassEffect(.clear, in: .rect(cornerRadius: Radius.card))
    }

    // MARK: Behaviour

    private func revealControls() {
        if !controlsVisible { withAnimation { controlsVisible = true } }
        NSCursor.unhide()
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, controller.isPlaying, !scrubbing, hoverTime == nil else { return }
            withAnimation { controlsVisible = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private func flashIcon(_ symbol: String) {
        withAnimation(Motion.snappy) { flash = symbol }
        Task { try? await Task.sleep(for: .milliseconds(450)); withAnimation(Motion.gentle) { flash = nil } }
    }

    private func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }

    private func togglePiP() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        revealControls()
        let shift = press.modifiers.contains(.shift)
        switch press.key {
        case .space: controller.togglePlay(); flashIcon(controller.isPlaying ? "pause.fill" : "play.fill")
        case .leftArrow: controller.skip(shift ? -60 : -10); flashIcon("gobackward")
        case .rightArrow: controller.skip(shift ? 60 : 10); flashIcon("goforward")
        case .upArrow: controller.volume = min(1, controller.volume + 0.1)
        case .downArrow: controller.volume = max(0, controller.volume - 0.1)
        case .escape:
            if NSApp.keyWindow?.styleMask.contains(.fullScreen) == true { toggleFullScreen() } else { close() }
        default:
            switch press.characters.lowercased() {
            case "f": toggleFullScreen()
            case "i": withAnimation(Motion.snappy) { showStats.toggle() }
            case "n": controller.playNext()
            case "p": if controller.mpv == nil { togglePiP() }
            case "m": controller.volume = controller.volume == 0 ? 1 : 0
            case "g": controller.subtitleOffset -= 0.1
            case "h": controller.subtitleOffset += 0.1
            case ",": controller.frameStep(false)
            case ".": controller.frameStep(true)
            case "[": controller.setRate(max(0.5, controller.rate - 0.25))
            case "]": controller.setRate(min(2, controller.rate + 0.25))
            case "s":
                if let subs = controller.part?.subtitles, !subs.isEmpty {
                    let i = subs.firstIndex { $0.id == controller.subtitle?.id }
                    controller.selectSubtitle(i == nil ? subs.first : (i! + 1 < subs.count ? subs[i! + 1] : nil))
                }
            case "a":
                if let auds = controller.part?.audio, auds.count > 1, let i = auds.firstIndex(where: { $0.id == controller.audio?.id }) {
                    controller.selectAudio(auds[(i + 1) % auds.count])
                }
            default: return .ignored
            }
        }
        return .handled
    }
}

/// AVPlayerLayer host with EDR enabled so HDR content shows its full range.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    var fill: Bool
    var onLayer: (AVPlayerLayer) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = LayerHost()
        v.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        layer.wantsExtendedDynamicRangeContent = true
        layer.backgroundColor = NSColor.black.cgColor
        v.playerLayer = layer
        v.layer?.addSublayer(layer)
        DispatchQueue.main.async { onLayer(layer) }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? LayerHost else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.35)
        v.playerLayer?.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
    }

    final class LayerHost: NSView {
        var playerLayer: AVPlayerLayer?
        override func layout() { super.layout(); playerLayer?.frame = bounds }
    }
}

/// System AirPlay route picker.
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(.white, for: .normal)
        return v
    }
    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}

struct SubtitleStyleSheet: View {
    @Binding var style: SubtitleStyle
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Subtitle Style").font(.title3.bold())
            ZStack {
                LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom)
                Text("The quick brown fox jumps over the lazy dog.")
                    .font(.system(size: 22 * style.size, weight: .semibold))
                    .foregroundStyle(style.color == "yellow" ? Color.yellow : .white)
                    .padding(.horizontal, style.background ? 10 : 0).padding(.vertical, style.background ? 3 : 0)
                    .background(style.background ? AnyShapeStyle(.black.opacity(0.55)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                    .shadow(color: .black, radius: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 16)
            }
            .frame(height: 140).clipShape(.rect(cornerRadius: Radius.card))
            LabeledContent("Size") { Slider(value: $style.size, in: 0.6...1.8).frame(width: 220) }
            LabeledContent("Position") { Slider(value: $style.bottomInset, in: 0.02...0.3).frame(width: 220) }
            Picker("Colour", selection: $style.color) { Text("White").tag("white"); Text("Yellow").tag("yellow") }.pickerStyle(.segmented)
            Toggle("Background box", isOn: $style.background)
            HStack { Spacer(); Button("Done") { style.save(); dismiss() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction) }
        }
        .padding(Space.xl)
        .frame(width: 420)
    }
}
