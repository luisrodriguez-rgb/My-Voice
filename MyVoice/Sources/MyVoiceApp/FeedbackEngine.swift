import Cocoa
import Foundation

/// Synthesizes crisp, ultra-lightweight in-memory micro-chimes (zero audio files on disk)
/// and triggers subtle macOS trackpad haptic pulses for dictation lifecycle events.
@MainActor
final class FeedbackEngine {
    enum Cue {
        case start
        case confirm
        case cancel
    }

    private let startWav: Data
    private let confirmWav: Data
    private let cancelWav: Data
    private var activeSound: NSSound?

    init() {
        // Warm ascending two-tone pluck (520 Hz -> 780 Hz, ~85 ms)
        self.startWav = Self.synthesizeWAV(notes: [
            (freq: 523.25, startMs: 0, durationMs: 48, gain: 0.14),
            (freq: 783.99, startMs: 26, durationMs: 62, gain: 0.15)
        ])
        // Crisp harmonic confirmation chime (659 Hz -> 988 Hz, ~95 ms)
        self.confirmWav = Self.synthesizeWAV(notes: [
            (freq: 659.25, startMs: 0, durationMs: 42, gain: 0.13),
            (freq: 987.77, startMs: 28, durationMs: 70, gain: 0.15)
        ])
        // Muted downward wood-tap for cancel (415 Hz -> 294 Hz, ~68 ms)
        self.cancelWav = Self.synthesizeWAV(notes: [
            (freq: 415.30, startMs: 0, durationMs: 36, gain: 0.11),
            (freq: 293.66, startMs: 20, durationMs: 48, gain: 0.10)
        ])
    }

    func play(_ cue: Cue, soundEnabled: Bool, hapticsEnabled: Bool) {
        if hapticsEnabled {
            let pattern: NSHapticFeedbackManager.FeedbackPattern
            switch cue {
            case .start: pattern = .alignment
            case .confirm: pattern = .levelChange
            case .cancel: pattern = .generic
            }
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }

        guard soundEnabled else { return }
        let wavData: Data
        switch cue {
        case .start: wavData = startWav
        case .confirm: wavData = confirmWav
        case .cancel: wavData = cancelWav
        }

        activeSound?.stop()
        if let sound = NSSound(data: wavData) {
            activeSound = sound
            sound.play()
        }
    }

    // MARK: - Procedural 44.1 kHz Mono 16-bit PCM WAV Synthesizer

    private static func synthesizeWAV(
        notes: [(freq: Double, startMs: Double, durationMs: Double, gain: Double)]
    ) -> Data {
        let sampleRate = 44_100
        let totalMs = notes.map { $0.startMs + $0.durationMs }.max() ?? 80
        let frameCount = max(1, Int(Double(sampleRate) * (totalMs + 12) / 1000.0))
        var mix = [Double](repeating: 0, count: frameCount)

        for note in notes {
            let startIdx = Int(Double(sampleRate) * note.startMs / 1000.0)
            let len = Int(Double(sampleRate) * note.durationMs / 1000.0)
            let attackSamples = max(1, Int(Double(sampleRate) * 0.004)) // 4 ms click-free attack

            for i in 0..<len {
                let idx = startIdx + i
                guard idx < frameCount else { break }
                let t = Double(i) / Double(sampleRate)
                let progress = Double(i) / Double(max(1, len))

                // Smooth fast attack + natural acoustic exponential decay
                let attackEnv = i < attackSamples ? (Double(i) / Double(attackSamples)) : 1.0
                let decayEnv = exp(-4.8 * progress) * (1.0 - progress * 0.15)
                let env = attackEnv * decayEnv

                // Fundamental sine + very subtle 2nd harmonic warmth
                let fundamental = sin(2.0 * .pi * note.freq * t)
                let harmonic = 0.18 * sin(2.0 * .pi * (note.freq * 2.0) * t)
                mix[idx] += (fundamental + harmonic) * note.gain * env
            }
        }

        let dataSize = frameCount * 2
        var wav = Data(capacity: 44 + dataSize)

        func appendASCII(_ s: String) { wav.append(contentsOf: s.utf8) }
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE32(UInt32(36 + dataSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE32(16)                      // PCM chunk size
        appendLE16(1)                       // AudioFormat = PCM
        appendLE16(1)                       // Channels = mono
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))  // ByteRate
        appendLE16(2)                       // BlockAlign
        appendLE16(16)                      // BitsPerSample
        appendASCII("data")
        appendLE32(UInt32(dataSize))

        for sample in mix {
            let clamped = max(-0.98, min(0.98, sample))
            let int16 = Int16(clamped * 32767.0)
            var le = int16.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        return wav
    }
}
