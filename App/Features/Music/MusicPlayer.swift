import SwiftUI
import AVFoundation
import MediaPlayer
import PilothouseKit
import PilothouseUI

/// Plays music from the media servers: a queue with shuffle and repeat, media keys and Control Center,
/// and plays reported back to the server (so play counts and "recently played" stay right).
@Observable @MainActor
final class MusicPlayer {
    static let shared = MusicPlayer()

    struct Track: Identifiable, Hashable {
        let item: MSItem
        let serverID: UUID
        /// Unique per queue slot, so the same song can be queued twice.
        let slot = UUID()
        var id: UUID { slot }
    }
    enum Repeat: String, CaseIterable { case off, all, one
        var symbol: String { self == .one ? "repeat.1" : "repeat" }
        var next: Repeat { self == .off ? .all : self == .all ? .one : .off }
    }

    private(set) var queue: [Track] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var error: String?
    var shuffle = false
    var repeatMode: Repeat = .off
    /// When the queue runs out, keep playing similar songs (same genre).
    var autoplay: Bool = UserDefaults.standard.object(forKey: "music.autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "music.autoplay") }
    }
    /// Full-window Now Playing.
    var expanded = false
    /// Colors of the current cover (dominant, vibrant).
    private(set) var tint: (Color, Color) = (Cinema.ink, Cinema.ember)
    var volume: Float = UserDefaults.standard.object(forKey: "music.volume") as? Float ?? 0.9 {
        didSet { player.volume = volume; UserDefaults.standard.set(volume, forKey: "music.volume") }
    }

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: ArraySlice<Track> { queue.indices.contains(index + 1) ? queue[(index + 1)...] : [] }
    var progress: Double { duration > 0 ? position / duration : 0 }

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private var stores: [UUID: MediaServerStore] = [:]
    @ObservationIgnored private var original: [Track] = []
    @ObservationIgnored private var session = UUID().uuidString
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var commandsReady = false

    private init() {
        player.volume = volume
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let ended = (n.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let current = self.player.currentItem, ended == ObjectIdentifier(current) else { return }
                self.finished()
            }
        }
    }

    /// What servers can stream untouched to AVPlayer; anything else is converted by the server.
    static let audioCapabilities: MSClientCapabilities = {
        var c = MSClientCapabilities()
        c.containers = ["mp3", "m4a", "mp4", "aac", "flac", "alac", "wav", "aiff", "aif", "caf"]
        c.audioCodecs = ["mp3", "aac", "alac", "flac", "pcm", "pcm_s16le", "pcm_s24le"]
        return c
    }()

    // MARK: Queue

    func play(_ tracks: [MSItem], startAt start: Int = 0, from store: MediaServerStore, shuffled: Bool = false) {
        let playable = tracks.filter { $0.kind == .track }
        guard !playable.isEmpty else { return }
        stores[store.config.id] = store
        original = playable.map { Track(item: $0, serverID: store.config.id) }
        shuffle = shuffled
        if shuffled {
            queue = original.shuffled()
            index = 0
        } else {
            queue = original
            index = min(max(0, start), queue.count - 1)
        }
        Sound.play(.open)
        load()
    }

    func playNext(_ tracks: [MSItem], from store: MediaServerStore) {
        stores[store.config.id] = store
        let new = tracks.filter { $0.kind == .track }.map { Track(item: $0, serverID: store.config.id) }
        guard !new.isEmpty else { return }
        if queue.isEmpty { queue = new; index = 0; load(); return }
        queue.insert(contentsOf: new, at: index + 1)
        Sound.play(.pop)
    }

    func addToQueue(_ tracks: [MSItem], from store: MediaServerStore) {
        stores[store.config.id] = store
        let new = tracks.filter { $0.kind == .track }.map { Track(item: $0, serverID: store.config.id) }
        guard !new.isEmpty else { return }
        if queue.isEmpty { queue = new; index = 0; load(); return }
        queue.append(contentsOf: new)
        Sound.play(.pop)
    }

    func jump(to track: Track) {
        guard let i = queue.firstIndex(of: track) else { return }
        index = i
        load()
    }

    func remove(_ track: Track) {
        guard let i = queue.firstIndex(of: track), i != index else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
    }

    func move(from source: IndexSet, to destination: Int) {
        let playing = current
        queue.move(fromOffsets: source, toOffset: destination)
        if let playing, let i = queue.firstIndex(of: playing) { index = i }
    }

    func toggleShuffle() {
        shuffle.toggle()
        guard let playing = current else { return }
        if shuffle {
            let rest = queue.filter { $0 != playing }.shuffled()
            queue = [playing] + rest
            index = 0
        } else {
            queue = original.isEmpty ? queue : original
            index = queue.firstIndex(of: playing) ?? 0
        }
        Sound.play(.tick)
    }

    func cycleRepeat() { repeatMode = repeatMode.next; Sound.play(.tick) }

    // MARK: Transport

    func toggle() {
        guard current != nil else { return }
        if isPlaying { pause() } else { resume() }
    }
    func pause() {
        guard isPlaying else { return }
        player.pause(); isPlaying = false
        updateNowPlayingRate()
        report(.paused, force: true)
    }
    func resume() {
        guard current != nil else { return }
        if player.currentItem == nil { load(); return }
        player.play(); isPlaying = true
        updateNowPlayingRate()
        report(.playing, force: true)
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count { index += 1 }
        else if repeatMode == .all { index = 0 }
        else if autoplay, let seed = current, let store = stores[seed.serverID] { continueRadio(after: seed, store: store); return }
        else { stop(); return }
        load()
    }

    /// Back to the start of the song, or to the previous one when near its start.
    func previous() {
        if position > 3 || index == 0 { seek(to: 0); return }
        index -= 1
        load()
    }

    private func continueRadio(after seed: Track, store: MediaServerStore) {
        isLoading = true
        Task {
            let more = await MusicLibraries.radio(from: seed.item, in: store, excluding: Set(queue.map(\.item.id)))
            guard current == seed else { return }
            isLoading = false
            guard !more.isEmpty else { stop(); return }
            let tracks = more.map { Track(item: $0, serverID: store.config.id) }
            queue.append(contentsOf: tracks)
            original.append(contentsOf: tracks)
            index += 1
            load()
        }
    }

    func seek(to seconds: TimeInterval) {
        position = max(0, min(seconds, duration))
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
    }

    func stop() {
        report(.stopped, force: true)
        loadTask?.cancel()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        queue = []; original = []; index = 0; position = 0; duration = 0
        expanded = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    // MARK: Loading

    private func finished() {
        report(.stopped, force: true)
        if repeatMode == .one { seek(to: 0); player.play(); return }
        next()
    }

    private func load() {
        guard let track = current, let store = stores[track.serverID] else { return }
        loadTask?.cancel()
        if player.currentItem != nil { report(.stopped, force: true) }
        session = UUID().uuidString
        isLoading = true
        error = nil
        position = 0
        duration = track.item.duration ?? 0
        setupCommands()
        LyricsStore.shared.load(track.item, store: store)
        loadTask = Task {
            do {
                let url: URL
                switch try await store.provider.playbackURL(for: track.item, options: MSStreamOptions(), capabilities: Self.audioCapabilities) {
                case .direct(let u): url = u
                case .hls(let u, let s, _): url = u; session = s
                }
                guard !Task.isCancelled, current == track else { return }
                let item = AVPlayerItem(url: url)
                item.preferredForwardBufferDuration = 30
                player.replaceCurrentItem(with: item)
                player.play()
                isPlaying = true
                isLoading = false
                publishNowPlaying(track, store: store)
                report(.playing, force: true)
                prefetchArtwork(after: track, store: store)
            } catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                self.error = error.localizedDescription
                // A song that can't be played is skipped instead of stopping the queue.
                try? await Task.sleep(for: .seconds(1.5))
                if current == track, index + 1 < queue.count { next() }
            }
        }
    }

    private func tick(_ t: Double) {
        guard current != nil, t.isFinite else { return }
        position = t
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        report(isPlaying ? .playing : .paused)
    }

    /// Plays are reported every 10 seconds (and at each change), which is what the servers use for scrobbling.
    private func report(_ state: MSPlaybackState, force: Bool = false) {
        guard let track = current, let store = stores[track.serverID] else { return }
        guard force || Date.now.timeIntervalSince(lastReport) > 10 else { return }
        lastReport = .now
        let pos = position, sid = session
        Task.detached { try? await store.provider.reportProgress(item: track.item, state: state, position: pos, sessionID: sid) }
    }

    // MARK: Artwork

    func coverURL(_ item: MSItem, store: MediaServerStore? = nil, width: Int = 600) -> URL? {
        let s = store ?? current.flatMap { stores[$0.serverID] }
        let path = item.thumb ?? item.grandparentThumb
        return s?.provider.imageURL(path, width: width, height: width)
    }

    func store(for track: Track) -> MediaServerStore? { stores[track.serverID] }

    private func prefetchArtwork(after track: Track, store: MediaServerStore) {
        Task {
            if let url = coverURL(track.item, store: store, width: 600) {
                let image = await ImagePipeline.shared.image(for: url, pixelWidth: 600)
                if let p = ImagePipeline.shared.palette(for: url) {
                    withAnimation(.easeInOut(duration: 0.9)) { tint = (p.dominant, p.vibrant) }
                }
                if let image, current == track {
                    let ns = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                    MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = nowPlayingArtwork(ns)
                }
            }
            for t in upNext.prefix(2) {
                if let u = coverURL(t.item, store: stores[t.serverID], width: 600) { _ = await ImagePipeline.shared.image(for: u, pixelWidth: 600) }
            }
        }
    }

    // MARK: System integration

    private func publishNowPlaying(_ track: Track, store: MediaServerStore) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.item.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let a = track.item.grandparentTitle { info[MPMediaItemPropertyArtist] = a }
        if let a = track.item.parentTitle { info[MPMediaItemPropertyAlbumTitle] = a }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    private func updateNowPlayingRate() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    /// Media keys and Control Center drive the music while a song is loaded.
    private func setupCommands() {
        guard !commandsReady else { return }
        commandsReady = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ action: @escaping @MainActor (MusicPlayer) -> Void) {
            cmd.isEnabled = true
            cmd.addTarget { _ in
                Task { @MainActor in
                    let m = MusicPlayer.shared
                    guard m.current != nil else { return }
                    action(m)
                }
                return .success
            }
        }
        on(c.playCommand) { $0.resume() }
        on(c.pauseCommand) { $0.pause() }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previous() }
        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { e in
            let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0
            Task { @MainActor in MusicPlayer.shared.seek(to: t) }
            return .success
        }
    }
}

/// MediaPlayer asks for the artwork on its own queue: the closure must not be tied to the main actor.
nonisolated private func nowPlayingArtwork(_ image: NSImage) -> MPMediaItemArtwork {
    nonisolated(unsafe) let image = image
    return MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
}
