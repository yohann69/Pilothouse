import SwiftUI
import CryptoKit
import PilothouseKit
import PilothouseUI

/// Finds and caches lyrics for the playing song: the media server's own first, the free online
/// sources (LRCLIB, Kugou) when allowed; word timing beats line timing beats plain text.
@Observable @MainActor
final class LyricsStore {
    static let shared = LyricsStore()

    enum State: Equatable { case idle, loading, found(Lyrics), none }
    private(set) var state: State = .idle
    private(set) var trackID: String?
    /// Seconds added to the playback clock (positive = lyrics later).
    var offset: TimeInterval = 0

    @ObservationIgnored private let service = LyricsService()
    @ObservationIgnored private var memory: [String: Lyrics] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    static var onlineEnabled: Bool { UserDefaults.standard.object(forKey: "music.onlineLyrics") as? Bool ?? true }

    var lyrics: Lyrics? { if case .found(let l) = state { return l } else { return nil } }

    func load(_ track: MSItem, store: MediaServerStore?) {
        guard track.id != trackID else { return }
        trackID = track.id
        offset = 0
        task?.cancel()
        let key = Self.key(track)
        if let hit = memory[key] ?? Self.readDisk(key) { memory[key] = hit; state = hit.lines.isEmpty ? .none : .found(hit); return }
        state = .loading
        let online = Self.onlineEnabled
        task = Task {
            async let server = Self.serverLyrics(track, store?.provider, source: store?.config.kind.displayName ?? "Server")
            async let web = online ? Self.onlineLyrics(track, service) : nil
            let (s, w) = await (server, web)
            guard !Task.isCancelled, trackID == track.id else { return }
            // Word timing first, then line timing; the server wins ties (it knows the exact file).
            let candidates: [Lyrics] = [s, w].compactMap { $0 }
            let pick: Lyrics? = LyricsService.best(candidates)
            if let pick {
                memory[key] = pick
                Self.writeDisk(key, pick)
                withAnimation(.easeOut(duration: 0.3)) { state = pick.lines.isEmpty ? .none : .found(pick) }
            } else {
                withAnimation(.easeOut(duration: 0.3)) { state = .none }
            }
        }
    }

    nonisolated private static func serverLyrics(_ track: MSItem, _ provider: (any MediaServerProvider)?, source: String) async -> Lyrics? {
        guard let text = await provider?.lyrics(for: track) else { return nil }
        return LyricsParser.lrc(text, source: source)
    }

    nonisolated private static func onlineLyrics(_ track: MSItem, _ service: LyricsService) async -> Lyrics? {
        guard !track.title.isEmpty else { return nil }
        let q = LyricsService.Query(title: clean(track.title), artist: track.grandparentTitle ?? "", album: track.parentTitle, duration: track.duration)
        return await service.fetch(q)
    }

    /// "Song (Remastered 2011)" → "Song", so the online sources find it.
    nonisolated
    static func clean(_ title: String) -> String {
        var t = title
        for pattern in [#"\s*[\(\[][^\)\]]*(remaster|live|mono|stereo|version|edit|mix|deluxe|bonus)[^\)\]]*[\)\]]"#, #"\s+-\s+.*(remaster|live|version|edit).*$"#] {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func key(_ t: MSItem) -> String {
        let raw = "\(t.grandparentTitle ?? "")|\(t.title)|\(Int(t.duration ?? 0))"
        return SHA256.hash(data: Data(raw.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static var folder: URL {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Pilothouse/Lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private static func readDisk(_ key: String) -> Lyrics? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(key + ".json")) else { return nil }
        return try? JSONDecoder().decode(Lyrics.self, from: d)
    }
    private static func writeDisk(_ key: String, _ l: Lyrics) {
        if let d = try? JSONEncoder().encode(l) { try? d.write(to: folder.appendingPathComponent(key + ".json"), options: .atomic) }
    }
}

extension MusicPlayer {
    /// The exact playback clock (the published `position` only ticks four times a second).
    var now: TimeInterval {
        let t = player.currentTime().seconds
        return t.isFinite ? t : position
    }
}

// MARK: - Views

/// Lyrics that follow the song: the current line lights up word by word, the rest fades with distance,
/// and the view glides to keep the current line in place. Click a line to jump there.
struct LyricsView: View {
    enum Style { case cinema, compact }
    var style: Style = .cinema
    @State private var current: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fontSize: CGFloat { style == .cinema ? 34 : 19 }
    private var bright: Color { style == .cinema ? Cinema.paper : .primary }

    var body: some View {
        let store = LyricsStore.shared
        let player = MusicPlayer.shared
        Group {
            switch store.state {
            case .idle, .loading:
                VStack(spacing: 12) {
                    ProgressView().controlSize(style == .cinema ? .regular : .small)
                    Text("Looking for lyrics…").font(.callout).foregroundStyle(style == .cinema ? Cinema.faint : .secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .none:
                VStack(spacing: 10) {
                    Image(systemName: "quote.bubble").font(.system(size: style == .cinema ? 40 : 26)).foregroundStyle(style == .cinema ? Cinema.faint : .secondary)
                    Text("No lyrics for this song").font(style == .cinema ? .title3.weight(.semibold) : .callout.weight(.semibold))
                        .foregroundStyle(style == .cinema ? Cinema.mist : .secondary)
                    if !LyricsStore.onlineEnabled {
                        Text("Online lyrics are off in Settings › Music.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .found(let lyrics):
                if lyrics.timing == .none { plain(lyrics) } else { synced(lyrics, player: player, store: store) }
            }
        }
    }

    private func plain(_ l: Lyrics) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: style == .cinema ? 14 : 8) {
                ForEach(l.lines) { line in
                    Text(line.text).font(.system(size: fontSize * 0.75, weight: .semibold)).foregroundStyle(bright.opacity(0.85))
                }
                credit(l)
            }
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
    }

    private func synced(_ l: Lyrics, player: MusicPlayer, store: LyricsStore) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(paused: !player.isPlaying)) { _ in
                    let t = player.now - store.offset
                    let idx = l.lineIndex(at: t)
                    VStack(alignment: .leading, spacing: style == .cinema ? 26 : 12) {
                        Color.clear.frame(height: style == .cinema ? 160 : 60)
                        if let first = l.lines.first, first.start > 4, (idx == nil) {
                            Breath(progress: max(0, min(1, t / first.start)), size: fontSize, color: bright)
                        }
                        ForEach(l.lines) { line in
                            row(line, index: line.id, current: idx, time: t, lyrics: l)
                                .id(line.id)
                                .onTapGesture { player.seek(to: line.start + store.offset); if !player.isPlaying { player.resume() } }
                        }
                        credit(l)
                        Color.clear.frame(height: style == .cinema ? 260 : 120)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: idx) { _, new in
                        current = new
                        guard let new else { return }
                        withAnimation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.86)) {
                            proxy.scrollTo(new, anchor: UnitPoint(x: 0, y: 0.32))
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onAppear {
                if let i = l.lineIndex(at: player.now - store.offset) { proxy.scrollTo(i, anchor: UnitPoint(x: 0, y: 0.32)) }
            }
            .overlay(alignment: .bottomTrailing) { offsetControl(store) }
        }
    }

    @ViewBuilder
    private func row(_ line: Lyrics.Line, index: Int, current: Int?, time: TimeInterval, lyrics: Lyrics) -> some View {
        let isCurrent = index == current
        let distance = current.map { abs(index - $0) } ?? (index + 1)
        let past = current.map { index < $0 } ?? false
        Group {
            if line.isGap {
                if isCurrent {
                    Breath(progress: max(0, min(1, (time - line.start) / max(0.1, line.end - line.start))), size: fontSize, color: bright)
                } else {
                    EmptyView()
                }
            } else if isCurrent && !line.words.isEmpty {
                WordFlow(spacing: 0, lineSpacing: fontSize * 0.18) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { _, w in
                        SungWord(word: w, time: time, size: fontSize, bright: bright, glow: style == .cinema)
                    }
                }
            } else {
                Text(line.text)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(bright.opacity(isCurrent ? 1 : past ? 0.28 : 0.42))
                    .shadow(color: isCurrent && style == .cinema ? .white.opacity(0.35) : .clear, radius: 12)
            }
        }
        .scaleEffect(isCurrent ? 1 : 0.94, anchor: .leading)
        .blur(radius: reduceMotion || style == .compact ? 0 : min(2.5, Double(max(0, distance - 1)) * 0.6))
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: isCurrent)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.isGap ? "Instrumental" : line.text)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }

    private func credit(_ l: Lyrics) -> some View {
        (Text("Lyrics from \(l.source)") + Text(l.timing == .word ? " · word by word" : ""))
            .font(.caption).foregroundStyle(style == .cinema ? Cinema.faint : .secondary)
            .padding(.top, 20)
    }

    /// Nudges the lyrics when they run early or late.
    private func offsetControl(_ store: LyricsStore) -> some View {
        HStack(spacing: 2) {
            Button { store.offset -= 0.25 } label: { Image(systemName: "minus") }.help("Lyrics earlier").accessibilityLabel("Lyrics earlier")
            Text(store.offset == 0 ? "Sync" : String(format: "%+.2fs", store.offset)).font(.caption2.monospacedDigit()).frame(minWidth: 44)
                .onTapGesture(count: 2) { store.offset = 0 }
            Button { store.offset += 0.25 } label: { Image(systemName: "plus") }.help("Lyrics later").accessibilityLabel("Lyrics later")
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.bold))
        .foregroundStyle(style == .cinema ? Cinema.mist : .secondary)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.black.opacity(style == .cinema ? 0.3 : 0.08), in: .capsule)
        .padding(10)
    }
}

/// One word filling up while it is sung, with a small lift and glow.
private struct SungWord: View {
    let word: Lyrics.Word
    let time: TimeInterval
    let size: CGFloat
    let bright: Color
    let glow: Bool

    var body: some View {
        let p = word.end > word.start ? max(0, min(1, (time - word.start) / (word.end - word.start))) : (time >= word.start ? 1 : 0)
        let active = p > 0 && p < 1
        let text = Text(word.text).font(.system(size: size, weight: .bold))
        text.foregroundStyle(bright.opacity(0.42))
            .overlay {
                text.foregroundStyle(bright)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: p),
                                                 .init(color: .clear, location: min(1, p + 0.08))],
                                         startPoint: .leading, endPoint: .trailing))
                    .shadow(color: glow && p > 0 ? .white.opacity(0.45 * (active ? 1 : 0.5)) : .clear, radius: active ? 14 : 8)
            }
            .offset(y: active ? -size * 0.06 * sin(p * .pi) : 0)
            .fixedSize()
    }
}

/// Three dots that fill during an instrumental break.
private struct Breath: View {
    let progress: Double
    let size: CGFloat
    let color: Color
    var body: some View {
        HStack(spacing: size * 0.35) {
            ForEach(0..<3) { i in
                let p = max(0, min(1, progress * 3 - Double(i)))
                Circle().fill(color.opacity(0.25 + 0.75 * p))
                    .frame(width: size * 0.32, height: size * 0.32)
                    .scaleEffect(0.8 + 0.35 * p)
            }
        }
        .frame(height: size * 1.2)
        .accessibilityLabel("Instrumental")
    }
}

/// Wraps its children like text, so a line of words can break across rows.
struct WordFlow: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { y += rowH + lineSpacing; x = 0; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxX = max(maxX, x)
        }
        return CGSize(width: min(maxX, width), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { y += rowH + lineSpacing; x = bounds.minX; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}
