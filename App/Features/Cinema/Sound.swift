import AVFoundation
import AppKit

/// Quiet, synthesized interface sounds for the Library: no audio files, generated once at launch.
/// Off when the user disables "Interface sounds" or macOS's "Play user interface sound effects".
@MainActor
enum Sound {
    enum Effect: CaseIterable { case tick, open, back, pop, play, swipe }

    private static let engine = AVAudioEngine()
    private static var players: [Effect: AVAudioPlayerNode] = [:]
    private static var buffers: [Effect: AVAudioPCMBuffer] = [:]
    private static var ready = false
    private static var lastTick = Date.distantPast

    static var enabled: Bool {
        let systemUISounds = UserDefaults(suiteName: "com.apple.systemsound")?.object(forKey: "com.apple.sound.uiaudio.enabled") as? Int ?? 1
        return (UserDefaults.standard.object(forKey: "cinema.sounds") as? Bool ?? true) && systemUISounds != 0
    }

    static func play(_ e: Effect) {
        guard enabled else { return }
        if e == .tick {   // hover ticks never machine-gun
            guard Date().timeIntervalSince(lastTick) > 0.06 else { return }
            lastTick = .now
        }
        setUp()
        guard ready, let p = players[e], let b = buffers[e] else { return }
        p.scheduleBuffer(b, at: nil, options: .interrupts)
        if !p.isPlaying { p.play() }
    }

    private static func setUp() {
        guard !ready else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        for e in Effect.allCases {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: engine.mainMixerNode, format: format)
            players[e] = p
            buffers[e] = render(e, format: format)
        }
        engine.mainMixerNode.outputVolume = 0.32
        do { try engine.start(); ready = true } catch { ready = false }
    }

    /// Each effect is a few lines of DSP: sine partials with soft envelopes, or filtered noise sweeps.
    private static func render(_ e: Effect, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let duration: Double = switch e { case .tick: 0.025; case .pop: 0.12; case .open: 0.38; case .back: 0.3; case .play: 0.6; case .swipe: 0.22 }
        let n = AVAudioFrameCount(duration * sr)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        buf.frameLength = n
        let out = buf.floatChannelData![0]
        var lp: Float = 0
        var seed: UInt32 = 0x1234_5678
        func noise() -> Float { seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(Int32(bitPattern: seed)) / Float(Int32.max) }
        for i in 0..<Int(n) {
            let t = Double(i) / sr, x = t / duration
            var s: Float = 0
            switch e {
            case .tick:
                s = Float(sin(2 * .pi * 2_400 * t) * exp(-t * 260)) * 0.35
            case .pop:
                let f = 520 + 380 * (1 - x)
                s = Float(sin(2 * .pi * f * t) * exp(-t * 30)) * 0.55
            case .open, .back, .swipe:
                // Band-limited noise "whoosh" whose brightness rises (open) or falls (back).
                let env = sin(.pi * min(1, x)) * (e == .swipe ? 0.5 : 0.7)
                let bright = e == .back ? (1 - x) : x
                let a = Float(0.02 + 0.25 * bright)
                lp += a * (noise() - lp)
                s = lp * Float(env) * 2.2
            case .play:
                // Soft major-ninth bloom.
                let env = (1 - exp(-t * 40)) * exp(-t * 4.5)
                s = Float((sin(2 * .pi * 392 * t) + 0.6 * sin(2 * .pi * 587.3 * t) + 0.4 * sin(2 * .pi * 880 * t)) * env) * 0.22
            }
            out[i] = s
        }
        return buf
    }
}
