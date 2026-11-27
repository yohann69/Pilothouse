import AppKit
import SwiftUI
import QuartzCore
import Libmpv

/// libmpv (via MPVKit, LGPL build) rendering into a Metal layer through MoltenVK (`vo=gpu-next`).
/// Plays what AVFoundation can't: PGS/ASS subtitles, lossless TrueHD/DTS-HD, Dolby Vision profile 7, any container.
@MainActor
final class MPVEngine {
    let layer = MPVMetalLayer()
    var onTime: (TimeInterval, TimeInterval) -> Void = { _, _ in }
    var onPause: (Bool) -> Void = { _ in }
    var onBuffering: (Bool) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onLoaded: () -> Void = {}

    nonisolated(unsafe) private var mpv: OpaquePointer?
    nonisolated let queue = DispatchQueue(label: "pilothouse.mpv.events")
    private var started = false
    var isRunning: Bool { mpv != nil }

    init() {
        layer.framebufferOnly = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.wantsExtendedDynamicRangeContent = true
    }

    /// Creates the mpv core the first time the layer is in a window (MoltenVK needs a real layer).
    func start() {
        guard !started, let handle = mpv_create() else { return }
        started = true
        mpv = handle
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &wid)
        for (k, v) in [("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"), ("hwdec", "videotoolbox"),
                       ("target-colorspace-hint", "yes"), ("ytdl", "no"), ("keep-open", "yes"), ("input-default-bindings", "no"),
                       ("osc", "no"), ("sub-scale-with-window", "yes"), ("audio-channels", "auto-safe"), ("demuxer-max-bytes", "400MiB"),
                       ("cache", "yes"), ("subs-fallback", "yes"), ("terminal", "no")] {
            mpv_set_option_string(handle, k, v)
        }
        #if DEBUG
        if let f = ProcessInfo.processInfo.environment["PILOTHOUSE_MPV_LOG"] { mpv_set_option_string(handle, "log-file", f) }
        #endif
        guard mpv_initialize(handle) >= 0 else { return }
        mpv_observe_property(handle, 1, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 2, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 3, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 4, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 5, "eof-reached", MPV_FORMAT_FLAG)
        let me = Unmanaged.passUnretained(self).toOpaque()
        mpv_set_wakeup_callback(handle, mpvWakeup, me)
    }

    private var time: Double = 0, duration: Double = 0

    nonisolated func drain() {
        guard let mpv else { return }
        while true {
            guard let ev = mpv_wait_event(mpv, 0)?.pointee, ev.event_id != MPV_EVENT_NONE else { return }
            switch ev.event_id {
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let p = UnsafeMutablePointer<mpv_event_property>(OpaquePointer(ev.data))?.pointee, let data = p.data else { continue }
                let name = String(cString: p.name)
                if p.format == MPV_FORMAT_DOUBLE {
                    let v = data.assumingMemoryBound(to: Double.self).pointee
                    Task { @MainActor in
                        if name == "time-pos" { self.time = v } else { self.duration = v }
                        self.onTime(self.time, self.duration)
                    }
                } else if p.format == MPV_FORMAT_FLAG {
                    let v = data.assumingMemoryBound(to: Int32.self).pointee != 0
                    Task { @MainActor in
                        switch name {
                        case "pause": self.onPause(v)
                        case "paused-for-cache": self.onBuffering(v)
                        case "eof-reached": if v { self.onEnd() }
                        default: break
                        }
                    }
                }
            case MPV_EVENT_FILE_LOADED:
                Task { @MainActor in self.onLoaded() }
            case MPV_EVENT_SHUTDOWN:
                return
            default: break
            }
        }
    }

    // MARK: Commands

    /// Commands and property changes are sent asynchronously: the main thread never waits on mpv's core.
    func command(_ args: [String]) {
        guard let mpv else { return }
        var cargs = args.map { strdup($0) } + [nil]
        defer { for p in cargs { free(p) } }
        cargs.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { _ = mpv_command_async(mpv, 0, $0) }
        }
    }
    func set(_ name: String, _ value: String) {
        guard let mpv else { return }
        var c: UnsafeMutablePointer<CChar>? = strdup(value)
        defer { free(c) }
        _ = mpv_set_property_async(mpv, 0, name, MPV_FORMAT_STRING, &c)
    }
    func get(_ name: String) -> String? {
        guard let mpv, let c = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    func load(_ url: URL, start: TimeInterval, audioIndex: Int?, subtitleIndex: Int?) {
        var opts = ["start=\(Int(start))"]
        opts.append(audioIndex.map { "aid=\($0)" } ?? "aid=auto")
        opts.append(subtitleIndex.map { "sid=\($0)" } ?? "sid=no")
        command(["loadfile", url.absoluteString, "replace", "-1", opts.joined(separator: ",")])
        set("pause", "no")
    }

    func setPaused(_ p: Bool) { set("pause", p ? "yes" : "no") }
    func seek(_ t: TimeInterval) { command(["seek", String(t), "absolute+exact"]) }
    func setSpeed(_ r: Float) { set("speed", String(r)) }
    func setVolume(_ v: Float) { set("volume", String(Int(v * 100))) }
    func setSubtitleDelay(_ d: TimeInterval) { set("sub-delay", String(d)) }
    func frameStep(_ forward: Bool) { command([forward ? "frame-step" : "frame-back-step"]) }

    /// mpv numbers tracks per type from 1 in file order; select by container stream index when known.
    func selectTrack(type: String, containerIndex: Int?, ordinal: Int?) {
        let prop = type == "audio" ? "aid" : "sid"
        guard let containerIndex, let count = get("track-list/count").flatMap(Int.init) else {
            set(prop, ordinal.map { String($0 + 1) } ?? "no"); return
        }
        for i in 0..<count where get("track-list/\(i)/type") == (type == "audio" ? "audio" : "sub") {
            if get("track-list/\(i)/ff-index").flatMap(Int.init) == containerIndex, let id = get("track-list/\(i)/id") {
                set(prop, id); return
            }
        }
        set(prop, ordinal.map { String($0 + 1) } ?? "no")
    }

    var stats: [String: String] {
        var s: [String: String] = ["Engine": "mpv (gpu-next)"]
        if let v = get("video-codec") { s["Video"] = v }
        if let a = get("audio-codec-name") { s["Audio"] = a + (get("audio-params/channel-count").map { " · \($0) ch" } ?? "") }
        if let h = get("hwdec-current") { s["Decoder"] = h == "no" ? "software" : h }
        if let p = get("video-params/primaries") { s["Colour"] = p + (get("video-params/gamma").map { " / \($0)" } ?? "") }
        if let d = get("frame-drop-count") { s["Dropped"] = d }
        return s
    }

    func stop() {
        guard let handle = mpv else { return }
        mpv = nil
        mpv_set_wakeup_callback(handle, nil, nil)
        mpv_terminate_destroy(handle)
    }
}

/// Called by libmpv on its own thread: never touch the main actor here, just hop to the event queue.
nonisolated private func mpvWakeup(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let engine = Unmanaged<MPVEngine>.fromOpaque(ctx).takeUnretainedValue()
    engine.queue.async { engine.drain() }
}

/// Workarounds for MoltenVK (from MPVKit's demo): ignore 1×1 drawable sizes; set EDR on the main thread.
nonisolated final class MPVMetalLayer: CAMetalLayer, @unchecked Sendable {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
    }
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            // Never `main.sync` here: mpv's render thread asks for EDR while the main thread may be waiting on mpv
            // (a deadlock that froze HDR / Dolby Vision files on their first frame).
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
            else { DispatchQueue.main.async { super.wantsExtendedDynamicRangeContent = newValue } }
        }
    }
}

/// Hosts the mpv Metal layer in SwiftUI.
struct MPVSurface: NSViewRepresentable {
    let engine: MPVEngine
    func makeNSView(context: Context) -> NSView {
        let v = MPVHostView()
        v.engine = engine
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}

    final class MPVHostView: NSView {
        var engine: MPVEngine?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let engine, window != nil else { return }
            wantsLayer = true
            layer = engine.layer
            engine.layer.contentsScale = window?.backingScaleFactor ?? 2
            layout()
            engine.start()
        }
        override func layout() {
            super.layout()
            guard let engine else { return }
            let scale = window?.backingScaleFactor ?? 2
            engine.layer.frame = bounds
            engine.layer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        }
    }
}

#if DEBUG
/// PILOTHOUSE_MPV_TEST=<file>: plays a local file with the mpv engine (engine checks without a media server).
struct MPVTestView: View {
    let path: String
    @State private var engine = MPVEngine()
    @State private var info = "loading"
    var body: some View {
        MPVSurface(engine: engine)
            .overlay(alignment: .topLeading) {
                Text(info).font(.caption.monospaced()).padding(6).background(.black.opacity(0.6)).foregroundStyle(.white).padding(40)
            }
            .task {
                engine.onTime = { p, d in info = String(format: "%.1f / %.1f s · ", p, d) + engine.stats.map { "\($0.key): \($0.value)" }.sorted().joined(separator: " · ") }
                for _ in 0..<40 where !engine.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
                engine.load(path.hasPrefix("http") ? URL(string: path)! : URL(fileURLWithPath: path), start: 0, audioIndex: nil, subtitleIndex: nil)
                engine.set("sid", "auto")
            }
    }
}
#endif
