import AVFoundation
import Foundation
import TinyASRSwift

/// Converts the hardware buffers of one capture session into 16 kHz mono Float32 chunks.
///
/// `process` and `flush` must run on the same serial queue; the remaining members are thread-safe.
final class PCMPipeline: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let targetFormat: AVAudioFormat
    private let onChunk: @Sendable (AudioCaptureEngine.Chunk) -> Void
    private var reusableOutBuffer: AVAudioPCMBuffer?
    // 1st-order ~80 Hz high-pass filter state (removes DC offset, fan/AC hum, and table/TV bass rumble).
    private var hpPrevIn: Float = 0
    private var hpPrevOut: Float = 0

    private let lock = NSLock()
    private var isDiscarded = false
    private var bufferSeconds: Double = 0.1

    init?(inputFormat: AVAudioFormat, onChunk: @escaping @Sendable (AudioCaptureEngine.Chunk) -> Void) {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(tinyASRSampleRate),
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: target) else {
            return nil
        }
        self.converter = converter
        self.targetFormat = target
        self.onChunk = onChunk
    }

    /// Drops every chunk from now on, including buffers already queued.
    func discard() {
        lock.withLock { isDiscarded = true }
    }

    func noteBufferDuration(_ seconds: Double) {
        lock.withLock { bufferSeconds = seconds }
    }

    /// How long to keep capturing after the user stops: one hardware buffer plus a small delivery margin.
    var tailSeconds: Double {
        lock.withLock { min(0.25, bufferSeconds + 0.04) }
    }

    func process(_ input: AVAudioPCMBuffer) {
        convert(input)
    }

    /// Emits the last samples still held inside the resampler. Call once, after the final `process`.
    func flush() {
        convert(nil)
    }

    private func convert(_ input: AVAudioPCMBuffer?) {
        guard !lock.withLock({ isDiscarded }) else { return }
        let ratio = targetFormat.sampleRate / max(1.0, converter.inputFormat.sampleRate)
        let requiredCapacity = AVAudioFrameCount(max(512, ceil(Double(input?.frameLength ?? 0) * ratio) + 64))

        if (reusableOutBuffer?.frameCapacity ?? 0) < requiredCapacity {
            reusableOutBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: requiredCapacity)
        }
        guard let outBuffer = reusableOutBuffer else { return }
        outBuffer.frameLength = 0

        final class SingleShotInput: @unchecked Sendable {
            var buffer: AVAudioPCMBuffer?
            init(_ buffer: AVAudioPCMBuffer?) { self.buffer = buffer }
        }
        let holder = SingleShotInput(input)
        let drainedStatus: AVAudioConverterInputStatus = (input == nil) ? .endOfStream : .noDataNow

        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            guard let next = holder.buffer else {
                outStatus.pointee = drainedStatus
                return nil
            }
            holder.buffer = nil
            outStatus.pointee = .haveData
            return next
        }

        guard error == nil, outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] else { return }
        var samples = Array(UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
        applyHighPass80Hz(&samples)
        onChunk(AudioCaptureEngine.Chunk(
            samples16k: samples,
            level: AudioCaptureEngine.computeNormalizedLevel(samples)
        ))
    }

    /// 1st-order high-pass filter (~80 Hz at 16 kHz, alpha ≈ 0.969) to strip DC offset and low-frequency rumble
    /// without introducing latency or macOS VoiceProcessing audio ducking.
    private func applyHighPass80Hz(_ samples: inout [Float]) {
        let alpha: Float = 0.969
        for i in samples.indices {
            let x = samples[i]
            let y = alpha * (hpPrevOut + x - hpPrevIn)
            samples[i] = y
            hpPrevIn = x
            hpPrevOut = y
        }
    }
}
