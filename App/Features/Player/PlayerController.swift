import SwiftUI
import AVFoundation
import AVKit
import MediaPlayer
import PilothouseKit
import PilothouseUI

/// What to play — the value the player window is opened with.
struct PlaybackRequest: Codable, Hashable {
    var server: UUID
    var itemID: String
    var fromStart = false
    var mediaIndex = 0
    var audioStreamID: String?
    var subtitleStreamID: String?
}

/// Subtitle appearance (PLAY-S6), stored in user defaults.
struct SubtitleStyle: Codable, Hashable {
    var size: Double = 1.0          // relative to window height
    var background = true
    var color = "white"             // white | yellow
    var bottomInset: Double = 0.08  // fraction of height
    static let key = "subtitleStyle"
    static func load() -> SubtitleStyle {
        (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode(SubtitleStyle.self, from: $0) } ?? SubtitleStyle()
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
}

/// Drives one playback session: loading, path decision, AVPlayer, tracks, markers,
/// progress reporting, trickplay, up next, Now Playing.
@MainActor
@Observable
final class PlayerController {
    let request: PlaybackRequest
    let player = AVPlayer()

    var item: MSItem?
    var plan: PlaybackPlan?
    var error: String?
    var isLoading = true
    var isPlaying = false
    var isBuffering = false
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var rate: Float = 1
    var mediaIndex = 0
    var audio: MSStream?
    var subtitle: MSStream?
    var subtitleTrack: SubtitleTrack?
    var subtitleOffset: TimeInterval = 0
    var visibleCues: [SubtitleCue] = []
    var style = SubtitleStyle.load()
    var trickplay: BIFArchive?
    var nextEpisode: MSItem?
    var upNextCountdown: Int?
    var stats: [String: String] = [:]
    var fillScreen = false
    var volume: Float = 1 { didSet { player.volume = volume; mpv?.setVolume(volume) } }
    /// Set while the lossless engine (mpv) is playing instead of AVPlayer.
    var mpv: MPVEngine?

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var reportTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private let sessionID = UUID().uuidString
    @ObservationIgnored private var hlsSession: String?
    @ObservationIgnored private var lastReported: TimeInterval = -100
    @ObservationIgnored private var scrobbled = false
    @ObservationIgnored private var upNextDismissed = false

    var store: MediaServerStore? { AppModel.shared.mediaServer(request.server) }
    var media: MSMedia? { item.flatMap { $0.media.indices.contains(mediaIndex) ? $0.media[mediaIndex] : $0.media.first } }
    var part: MSPart? { media?.parts.first }
    var activeMarker: MSMarker? { item?.markers.first { $0.type != .chapter && position >= $0.start && position < $0.end - 1 } }

    init(request: PlaybackRequest) {
        self.request = request
        self.mediaIndex = request.mediaIndex
        player.allowsExternalPlayback = true
        player.appliesMediaSelectionCriteriaAutomatically = false
    }

    // MARK: Loading

    func start() async {
        guard let store else { error = "This media server is no longer connected."; return }
        do {
            let i = try await store.provider.item(request.itemID)
            item = i
            duration = i.duration ?? 0
            chooseTracks(i)
            try await load(at: request.fromStart ? 0 : (i.resumePosition ?? 0))
            setupNowPlaying()
            Task { await loadTrickplay() }
            Task { await findNextEpisode() }
        } catch {
            self.error = error.localizedDescription
            isLoading = false
        }
    }

    private func chooseTracks(_ i: MSItem) {
        guard let part = i.media.indices.contains(mediaIndex) ? i.media[mediaIndex].parts.first : i.media.first?.parts.first else { return }
        let prefs = TrackPreferenceStore.preferences(for: i)
        let auto = prefs.select(in: part)
        audio = request.audioStreamID.flatMap { id in part.audio.first { $0.id == id } } ?? auto.audio
        subtitle = request.subtitleStreamID.flatMap { id in part.subtitles.first { $0.id == id } } ?? auto.subtitle
    }

    /// (Re)load the stream at `time` with the current version/tracks.
    func load(at time: TimeInterval) async throws {
        MusicPlayer.shared.pause()   // a video takes over the speakers
        guard let store, let item, let part else { throw APIError.decoding("No playable media") }
        isLoading = true
        let preference = PlaybackPreference(rawValue: UserDefaults.standard.string(forKey: Prefs.playbackPreference) ?? "") ?? .automatic
        let planner = PlaybackPlanner(capabilities: Self.capabilities, losslessAvailable: true, preference: preference)
        let plan = planner.plan(part: part, audio: audio, subtitle: subtitle)
        self.plan = plan
        if plan.path == .lossless {
            try await loadLossless(at: time)
            return
        }
        if mpv != nil { mpv?.stop(); mpv = nil }

        var opts = MSStreamOptions()
        opts.mediaID = media?.id
        opts.audioStreamID = audio?.id
        opts.subtitleStreamID = plan.burnSubtitles ? subtitle?.id : nil
        opts.burnSubtitles = plan.burnSubtitles
        opts.allowVideoTranscode = plan.path == .transcode
        opts.startAt = time
        if let old = hlsSession { await store.provider.stopTranscode(sessionID: old); hlsSession = nil }
        let target = try await store.provider.playbackURL(for: item, options: opts, capabilities: Self.capabilities)

        let url: URL
        var seekTo = time
        switch target {
        case .direct(let u): url = u
        case .hls(let u, let session, let timeline):
            url = u; hlsSession = session
            // Offset playlists already start at `startAt`; whole-file playlists (Plex, Jellyfin, Emby)
            // cover the entire item, so seek there (Plex also sets EXT-X-START; seeking again is harmless).
            seekTo = timeline == .startsAtOffset ? 0 : time
        }
        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 20
        if case .hls = target { playerItem.preferredPeakBitRate = 0 }
        observe(playerItem, hlsOffset: time - seekTo)
        player.replaceCurrentItem(with: playerItem)
        if seekTo > 1 { await player.seek(to: CMTime(seconds: seekTo, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        await loadSubtitle()
        player.rate = rate
        player.play()
        isLoading = false
        startReporting()
    }

    /// For HLS sessions whose playlist starts at the offset, the player's clock starts at 0.
    @ObservationIgnored private var clockOffset: TimeInterval = 0

    private func observe(_ playerItem: AVPlayerItem, hlsOffset: TimeInterval) {
        clockOffset = hlsOffset
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = status == .playing
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                self.updateNowPlayingRate()
                self.report(state: status == .paused ? .paused : .playing)
            }
        }
    }

    private func tick(_ seconds: TimeInterval) {
        guard seconds.isFinite, mpv == nil else { return }
        position = seconds + clockOffset
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0, clockOffset == 0 { duration = d }
        afterTick()
    }

    /// Shared by both engines after the clock moves.
    private func afterTick() {
        visibleCues = mpv == nil ? (subtitleTrack?.cues(at: position, offset: subtitleOffset) ?? []) : []
        updateStats()
        // Watched at ~90 %.
        if !scrobbled, duration > 0, position / duration > 0.9 {
            scrobbled = true
            Task { try? await store?.provider.setWatched(request.itemID, watched: true) }
        }
        evaluateUpNext()
        if Int(position) % 5 == 0 { updateNowPlayingElapsed() }
    }

    // MARK: Transport

    func togglePlay() {
        if let mpv { mpv.setPaused(isPlaying); return }
        if isPlaying { player.pause() } else { player.rate = rate; player.play() }
    }

    func seek(to t: TimeInterval) {
        let target = max(0, min(duration > 0 ? duration - 1 : t, t))
        if let mpv { position = target; mpv.seek(target); upNextDismissed = false; return }
        // HLS sessions started at an offset can only seek inside the generated stream.
        let local = target - clockOffset
        if local < 0, hlsSession != nil {
            Task { try? await load(at: target) }
            return
        }
        position = target
        player.seek(to: CMTime(seconds: local, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        upNextDismissed = false
    }

    func skip(_ delta: TimeInterval) { seek(to: position + delta) }

    func setRate(_ r: Float) {
        rate = r
        mpv?.setSpeed(r)
        player.currentItem?.audioTimePitchAlgorithm = .timeDomain
        if isPlaying { player.rate = r }
    }

    func frameStep(_ forward: Bool) {
        if let mpv { mpv.frameStep(forward); return }
        player.pause()
        player.currentItem?.step(byCount: forward ? 1 : -1)
    }

    // MARK: Tracks

    func selectAudio(_ s: MSStream) {
        guard s.id != audio?.id else { return }
        audio = s
        persistStreams()
        rememberLanguages()
        if let mpv {   // mpv switches tracks in place, no reload
            mpv.selectTrack(type: "audio", containerIndex: s.index, ordinal: part?.audio.firstIndex(of: s))
            return
        }
        Task { try? await load(at: position) }
    }

    func selectSubtitle(_ s: MSStream?) {
        subtitle = s
        persistStreams()
        rememberLanguages()
        if let mpv {   // mpv renders every subtitle format itself (PGS, ASS styling…)
            mpv.selectTrack(type: "sub", containerIndex: s?.index, ordinal: s.flatMap { part?.subtitles.firstIndex(of: $0) })
            if s == nil { mpv.set("sid", "no") }
            visibleCues = []
            return
        }
        if let s, s.isImageSubtitle {
            // Image subtitles need a burn-in (lossless engine arrives in M4).
            Task { try? await load(at: position) }
        } else {
            Task { await loadSubtitle() }
        }
    }

    func selectVersion(_ index: Int) {
        guard index != mediaIndex, let item else { return }
        mediaIndex = index
        chooseTracks(item)
        Task { try? await load(at: position) }
    }

    private func persistStreams() {
        guard let part, let item else { return }
        let a = audio?.id, s = subtitle?.id
        Task { try? await store?.provider.setStreams(partID: part.id, itemID: item.id, audioStreamID: a, subtitleStreamID: s) }
    }

    /// Learn per-show language preferences from explicit choices.
    private func rememberLanguages() {
        guard let item, item.kind == .episode, let show = item.grandparentID else { return }
        var p = TrackPreferenceStore.preferences(for: item)
        if let l = audio?.languageCode { p.audioLanguages = [l] + p.audioLanguages.filter { TrackPreferences.normalizeLanguage($0) != TrackPreferences.normalizeLanguage(l) } }
        if subtitle == nil { p.subtitleMode = .forcedOnly } else if let l = subtitle?.languageCode {
            p.subtitleLanguages = [l]
            p.subtitleMode = subtitle!.isForced ? .forcedOnly : .always
        }
        TrackPreferenceStore.save(p, show: show)
    }

    private func loadSubtitle() async {
        subtitleTrack = nil
        visibleCues = []
        guard let s = subtitle, !s.isImageSubtitle, let item, let url = store?.provider.subtitleURL(s, item: item) else { return }
        if let (data, _) = try? await URLSession.shared.data(from: url), let t = SubtitleTrack(data: data) {
            subtitleTrack = t
        }
    }

    // MARK: Markers & up next

    func skipMarker() {
        guard let m = activeMarker else { return }
        if m.type == .credits, nextEpisode != nil { playNext(); return }
        seek(to: m.end)
    }

    private func findNextEpisode() async {
        guard let item, item.kind == .episode, let season = item.parentID, let show = item.grandparentID, let store else { return }
        let eps = (try? await store.provider.children(of: season)) ?? []
        if let idx = eps.firstIndex(where: { $0.id == item.id }), idx + 1 < eps.count { nextEpisode = eps[idx + 1]; return }
        let seasons = (try? await store.provider.children(of: show)) ?? []
        if let si = seasons.firstIndex(where: { $0.id == season }), si + 1 < seasons.count {
            nextEpisode = (try? await store.provider.children(of: seasons[si + 1].id))?.first
        }
    }

    private func evaluateUpNext() {
        guard let next = nextEpisode, !upNextDismissed, duration > 60, upNextCountdown == nil else { return }
        let credits = item?.markers.first { $0.type == .credits }
        let trigger = credits?.start ?? (duration - 25)
        guard position >= trigger else { return }
        _ = next
        upNextCountdown = 10
        countdownTask = Task { [weak self] in
            while let self, let c = self.upNextCountdown, c > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if self.isPlaying { self.upNextCountdown = c - 1 }
            }
            if let self, self.upNextCountdown == 0 { self.playNext() }
        }
    }

    func cancelUpNext() {
        countdownTask?.cancel()
        upNextCountdown = nil
        upNextDismissed = true
    }

    /// Set by the window to replace the current request.
    var onPlayNext: ((PlaybackRequest) -> Void)?

    func playNext() {
        countdownTask?.cancel()
        upNextCountdown = nil
        guard let next = nextEpisode else { return }
        stop()
        onPlayNext?(PlaybackRequest(server: request.server, itemID: next.id))
    }

    // MARK: Trickplay

    private func loadTrickplay() async {
        guard let item, let url = store?.provider.trickplayURL(for: item) else { return }
        if let (data, _) = try? await URLSession.shared.data(from: url) { trickplay = BIFArchive(data: data) }
    }

    func thumbnail(at t: TimeInterval) -> NSImage? {
        trickplay?.image(at: t).flatMap { NSImage(data: $0) }
    }

    // MARK: Reporting

    private func startReporting() {
        reportTask?.cancel()
        reportTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self else { return }
                self.report(state: self.isPlaying ? .playing : .paused)
            }
        }
    }

    private func report(state: MSPlaybackState) {
        guard let item, let store else { return }
        let pos = position, sid = sessionID
        if state == .playing, abs(pos - lastReported) < 5 { return }
        lastReported = pos
        Task { try? await store.provider.reportProgress(item: item, state: state, position: pos, sessionID: sid) }
    }

    func stop() {
        reportTask?.cancel()
        countdownTask?.cancel()
        if let item, let store {
            let pos = position, sid = sessionID, session = hlsSession
            Task {
                try? await store.provider.reportProgress(item: item, state: .stopped, position: pos, sessionID: sid)
                if let session { await store.provider.stopTranscode(sessionID: session) }
                await store.load(force: true)
            }
        }
        mpv?.stop()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver); self.timeObserver = nil }
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Stats (PLAY-V4)

    private func updateStats() {
        if let mpv {
            var st = mpv.stats
            st["Path"] = "Lossless (original file)"
            stats = st
            return
        }
        guard Int(position * 4) % 8 == 0 else { return }
        var s: [String: String] = [:]
        s["Path"] = plan?.path.badge ?? "—"
        if let conv = plan?.audioConversion { s["Audio"] = conv }
        if let v = part?.video { s["Video"] = [v.codec.uppercased(), v.width.map { "\($0)×\(v.height ?? 0)" }, v.dynamicRange?.label].compactMap { $0 }.joined(separator: " · ") }
        if let a = audio { s["Track"] = a.displayTitle }
        if let ev = player.currentItem?.accessLog()?.events.last {
            if ev.indicatedBitrate > 0 { s["Bitrate"] = "\(Int(ev.indicatedBitrate / 1_000_000)) Mbps" }
            if ev.observedBitrate > 0 { s["Throughput"] = "\(Int(ev.observedBitrate / 1_000_000)) Mbps" }
            s["Dropped frames"] = "\(ev.numberOfDroppedVideoFrames)"
            s["Stalls"] = "\(ev.numberOfStalls)"
        }
        let buffered = player.currentItem?.loadedTimeRanges.first?.timeRangeValue
        if let b = buffered { s["Buffer"] = String(format: "%.0f s", (b.start.seconds + b.duration.seconds) - (position - clockOffset)) }
        stats = s
    }

    // MARK: Now Playing

    private func setupNowPlaying() {
        guard let item else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if let show = item.grandparentTitle { info[MPMediaItemPropertyArtist] = show }
        if let code = item.episodeCode { info[MPMediaItemPropertyAlbumTitle] = code }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.player.play() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.player.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.togglePlay() }; return .success }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(10) }; return .success }
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(-10) }; return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { let t = e.positionTime; Task { @MainActor in self?.seek(to: t) } }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.playNext() }; return .success }
    }

    private func updateNowPlayingElapsed() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
    }

    private func updateNowPlayingRate() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(rate) : 0
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    /// Lossless path: the original file, untouched, played by mpv (tracks, subtitles and HDR handled locally).
    private func loadLossless(at time: TimeInterval) async throws {
        guard let store, let item else { return }
        if let old = hlsSession { await store.provider.stopTranscode(sessionID: old); hlsSession = nil }
        player.pause(); player.replaceCurrentItem(with: nil)
        var opts = MSStreamOptions()
        opts.mediaID = media?.id
        opts.audioStreamID = audio?.id
        opts.startAt = time
        guard case .direct(let url) = try await store.provider.playbackURL(for: item, options: opts, capabilities: Self.everything) else {
            throw APIError.decoding("The server didn't offer the original file")
        }
        let engine = mpv ?? MPVEngine()
        engine.onTime = { [weak self] pos, dur in
            guard let self else { return }
            self.position = pos
            if dur > 0 { self.duration = dur }
            self.afterTick()
        }
        engine.onPause = { [weak self] paused in
            guard let self else { return }
            self.isPlaying = !paused
            self.updateNowPlayingRate()
            self.report(state: paused ? .paused : .playing)
        }
        engine.onBuffering = { [weak self] b in self?.isBuffering = b }
        engine.onLoaded = { [weak self] in
            guard let self, let engine = self.mpv else { return }
            engine.selectTrack(type: "audio", containerIndex: self.audio?.index, ordinal: self.audio.flatMap { self.part?.audio.firstIndex(of: $0) })
            if let s = self.subtitle {
                engine.selectTrack(type: "sub", containerIndex: s.index, ordinal: self.part?.subtitles.firstIndex(of: s))
            }
            engine.setSpeed(self.rate)
            engine.setVolume(self.volume)
            self.isLoading = false
        }
        mpv = engine
        subtitleTrack = nil; visibleCues = []
        clockOffset = 0
        // The surface creates the mpv core when it reaches a window; wait for it, then load.
        for _ in 0..<40 where !engine.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        engine.load(url, start: time, audioIndex: nil, subtitleIndex: nil)
        startReporting()
    }

    /// Everything mpv can open: the server sends the original file whatever it contains.
    static var everything: MSClientCapabilities {
        var c = capabilities
        c.containers = ["mkv", "matroska", "webm", "mp4", "mov", "m4v", "avi", "ts", "mpegts", "m2ts", "wmv", "asf", "flv", "ogg", "mpeg", "vob"]
        c.videoCodecs = ["h264", "hevc", "av1", "vp9", "vp8", "mpeg2video", "mpeg4", "vc1", "wmv3", "msmpeg4v3"]
        c.audioCodecs = ["aac", "ac3", "eac3", "truehd", "dts", "dca", "flac", "alac", "mp3", "mp2", "opus", "vorbis", "pcm", "wmav2", "mlp"]
        c.subtitleFormats = ["srt", "subrip", "ass", "ssa", "pgs", "hdmv_pgs_subtitle", "dvd_subtitle", "vobsub", "webvtt", "mov_text", "dvb_subtitle"]
        c.maxWidth = 7680; c.maxHeight = 4320
        return c
    }

    /// What this Mac decodes natively (sent to servers so they don't transcode needlessly).
    static var capabilities: MSClientCapabilities {
        var c = MSClientCapabilities()
        if let screen = NSScreen.main {
            let px = screen.frame.size.applying(.init(scaleX: screen.backingScaleFactor, y: screen.backingScaleFactor))
            c.maxWidth = max(1920, Int(max(px.width, px.height)))
            c.maxHeight = max(1080, Int(min(px.width, px.height)))
            c.supportsHDR = screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
        }
        if c.maxWidth < 3840 { c.maxWidth = 3840; c.maxHeight = 2160 } // AVPlayer downscales 4K fine
        return c
    }
}

/// Per-show and global language preferences, persisted in the local store.
@MainActor
enum TrackPreferenceStore {
    static func global() -> TrackPreferences {
        AppModel.shared.localStore?.preference(TrackPreferences.self, for: "tracks.global") ?? {
            var p = TrackPreferences()
            let lang = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
            p.audioLanguages = [lang]
            p.subtitleLanguages = [lang]
            return p
        }()
    }
    static func saveGlobal(_ p: TrackPreferences) { AppModel.shared.localStore?.setPreference(p, for: "tracks.global") }
    static func preferences(for item: MSItem) -> TrackPreferences {
        if let show = item.grandparentID ?? (item.kind == .show ? item.id : nil),
           let p = AppModel.shared.localStore?.preference(TrackPreferences.self, for: "tracks.show.\(show)") { return p }
        return global()
    }
    static func save(_ p: TrackPreferences, show: String) { AppModel.shared.localStore?.setPreference(p, for: "tracks.show.\(show)") }
}
