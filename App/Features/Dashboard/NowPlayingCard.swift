import SwiftUI
import PilothouseKit
import PilothouseUI

/// A live stream on one of the connected media servers.
struct ServerSession: Identifiable, Hashable {
    let server: MediaServerStore
    let session: MSSession
    var id: String { "\(server.config.id)|\(session.id)" }
    static func == (a: ServerSession, b: ServerSession) -> Bool { a.id == b.id && a.session == b.session }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// Dashboard "Now Playing": every active stream across media servers, refreshed every 5 s while visible,
/// with a Stop action (optional message shown on the viewer's screen).
struct NowPlayingCard: View {
    @Environment(AppModel.self) private var app
    @State private var sessions: [ServerSession] = []
    @State private var failures: [String] = []
    @State private var loaded = false
    @State private var stopping: ServerSession?
    @State private var reason = ""

    var body: some View {
        // Only takes room while something plays (or a server can't be reached); the polling keeps running.
        Group {
            if !sessions.isEmpty || !failures.isEmpty { card.transition(.move(edge: .top).combined(with: .opacity)) }
            else { Color.clear.frame(height: 0) }
        }
        .animation(Motion.smooth, value: sessions.count)
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var card: some View {
        GlassCard(title: DashboardCard.nowPlaying.title, symbol: DashboardCard.nowPlaying.symbol, tint: .pink) {
            if !sessions.isEmpty {
                HStack(spacing: 12) {
                    StatTile(title: "Streams", value: "\(sessions.count)", symbol: "play.tv", tint: .pink)
                    StatTile(title: "Transcoding", value: "\(sessions.filter(\.session.isTranscoding).count)",
                             symbol: "cpu", tint: sessions.contains(where: \.session.isTranscoding) ? .orange : .secondary)
                    if bandwidth > 0 {
                        StatTile(title: "Bandwidth", value: Self.rate(bandwidth), symbol: "speedometer", tint: .teal)
                    }
                }
            }
            if sessions.isEmpty {
                Label(loaded ? "Nobody is watching right now." : "Looking for streams…", systemImage: "moon.zzz")
                    .foregroundStyle(.secondary)
            }
            ForEach(sessions) { s in
                SessionRow(entry: s, showsServer: app.allMediaServers.count > 1) { stopping = s; reason = "" }
                if s.id != sessions.last?.id { Divider() }
            }
            ForEach(failures, id: \.self) { f in
                Label(f, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
        }
        .alert("Stop Playback", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } })) {
            TextField("Message (optional)", text: $reason)
            Button("Stop", role: .destructive) {
                guard let s = stopping else { return }
                let message = reason
                app.run(String(localized: "Playback stopped")) {
                    try await s.server.provider.stopSession(s.session, reason: message)
                    try? await Task.sleep(for: .seconds(1))
                    await load()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let s = stopping {
                Text("\(s.session.user.isEmpty ? String(localized: "This viewer") : s.session.user) will stop watching \(s.session.item.title). The message is shown on their screen when the player supports it.")
            }
        }
    }

    private var bandwidth: Int { sessions.reduce(0) { $0 + ($1.session.bandwidthKbps ?? 0) } }

    static func rate(_ kbps: Int) -> String {
        kbps >= 1000 ? String(format: "%.1f Mbps", Double(kbps) / 1000) : "\(kbps) kbps"
    }

    private func load() async {
        let servers = app.allMediaServers
        let results = await withTaskGroup(of: (Int, Result<[MSSession], Error>).self) { g in
            for (i, s) in servers.enumerated() {
                let provider = s.provider
                g.addTask { do { return (i, .success(try await provider.sessions())) } catch { return (i, .failure(error)) } }
            }
            var out: [(Int, Result<[MSSession], Error>)] = []
            for await r in g { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }
        var all: [ServerSession] = [], errors: [String] = []
        for (i, r) in results {
            switch r {
            case .success(let list): all += list.map { ServerSession(server: servers[i], session: $0) }
            case .failure(let e): errors.append("\(servers[i].name): \(e.localizedDescription)")
            }
        }
        // Playing first, then by user, so rows don't jump around between refreshes.
        all.sort { ($0.session.isPaused ? 1 : 0, $0.session.user, $0.id) < ($1.session.isPaused ? 1 : 0, $1.session.user, $1.id) }
        withAnimation(.smooth) { sessions = all; failures = errors; loaded = true }
    }
}

private struct SessionRow: View {
    let entry: ServerSession
    var showsServer: Bool
    var stop: () -> Void
    private var s: MSSession { entry.session }
    private var server: MediaServerStore { entry.server }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RemoteImage(server.poster(s.item, width: 120), pixelWidth: 120) {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary).overlay(Image(systemName: "film").foregroundStyle(.secondary))
            }
            .frame(width: 46, height: 69)
            .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                        if let sub = subtitle { Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 6)
                    Button(action: stop) { Image(systemName: "stop.circle") }
                        .buttonStyle(.borderless).foregroundStyle(.red)
                        .help("Stop this stream…")
                }
                HStack(spacing: 6) {
                    avatar
                    Text(s.user.isEmpty ? String(localized: "Unknown user") : s.user).font(.caption.weight(.medium))
                    Text("·").foregroundStyle(.tertiary)
                    Image(systemName: deviceSymbol).font(.caption2).foregroundStyle(.secondary)
                    Text([s.player, s.device].compactMap { $0?.nilIfEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 8) {
                    Image(systemName: s.isPaused ? "pause.fill" : s.state == "buffering" ? "hourglass" : "play.fill")
                        .font(.caption2).foregroundStyle(s.isPaused ? .orange : .green)
                        .help(s.isPaused ? "Paused" : s.state == "buffering" ? "Buffering" : "Playing")
                    LinearProgress(value: s.progress ?? 0, tint: s.isPaused ? .orange : .pink, height: 4)
                    Text(timeText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
                HStack(spacing: 6) {
                    Pill(text: decisionLabel, color: decisionColor, symbol: decisionSymbol)
                    if let kbps = s.bandwidthKbps, kbps > 0 {
                        Pill(text: NowPlayingCard.rate(kbps), color: .teal, symbol: "speedometer")
                    }
                    if let local = s.isLocal {
                        Pill(text: local ? "Local" : "Remote", color: .secondary, symbol: local ? "house" : "globe")
                    }
                    if showsServer { Pill(text: server.name, color: .secondary, symbol: "server.rack") }
                }
                if !details.isEmpty {
                    Text(details).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private var title: String {
        if s.item.kind == .episode, let show = s.item.grandparentTitle { return show }
        if s.item.kind == .track, let artist = s.item.grandparentTitle { return "\(s.item.title) — \(artist)" }
        return s.item.year.map { "\(s.item.title) (\($0))" } ?? s.item.title
    }

    private var subtitle: String? {
        if s.item.kind == .episode { return [s.item.episodeCode, s.item.title].compactMap { $0 }.joined(separator: " · ") }
        if s.item.kind == .track { return s.item.parentTitle }
        return nil
    }

    private var timeText: String {
        let d = s.item.duration ?? s.item.media.first?.duration
        return d.map { "\(Fmt.clock(s.position)) / \(Fmt.clock($0))" } ?? Fmt.clock(s.position)
    }

    @ViewBuilder private var avatar: some View {
        let url: URL? = s.userThumb.flatMap { $0.hasPrefix("http") ? URL(string: $0) : server.image($0, width: 40) }
        RemoteImage([url], pixelWidth: 40) { Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary) }
            .frame(width: 16, height: 16).clipShape(.circle)
    }

    private var deviceSymbol: String {
        let d = "\(s.player) \(s.device ?? "")".lowercased()
        if d.contains("tv") || d.contains("roku") || d.contains("shield") || d.contains("fire") { return "tv" }
        if d.contains("iphone") || d.contains("android") && !d.contains("tv") || d.contains("mobile") { return "iphone" }
        if d.contains("ipad") { return "ipad" }
        if d.contains("web") || d.contains("chrome") || d.contains("firefox") || d.contains("safari") { return "globe" }
        return "desktopcomputer"
    }

    private var decisionLabel: String {
        switch s.decision {
        case "transcode": "Transcoding"
        case "copy": "Direct stream"
        default: "Direct play"
        }
    }
    private var decisionColor: Color { s.decision == "transcode" ? .orange : s.decision == "copy" ? .blue : .green }
    private var decisionSymbol: String { s.decision == "transcode" ? "cpu" : s.decision == "copy" ? "arrow.triangle.swap" : "checkmark.circle" }

    /// "Video transcode · Audio copy — Video codec not supported"
    private var details: String {
        guard s.decision != "directplay" else { return "" }
        func word(_ d: String?) -> String? {
            switch d { case "transcode": String(localized: "transcode"); case "copy": String(localized: "copy"); case "directplay": String(localized: "direct"); default: nil }
        }
        let parts = [("Video", s.videoDecision), ("Audio", s.audioDecision), ("Container", s.containerDecision)]
            .compactMap { label, d in word(d).map { "\(label) \($0)" } }
            .joined(separator: " · ")
        let why = s.transcodeReasons.joined(separator: ", ")
        return [parts, why].filter { !$0.isEmpty }.joined(separator: " — ")
    }
}
