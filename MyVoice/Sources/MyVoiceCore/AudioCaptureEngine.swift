import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import TinyASRSwift

/// Captures live microphone audio with `AVAudioEngine` and converts it on a serial queue
/// into 16 kHz mono Float32 PCM chunks suitable for `TinyASRSession`.
///
/// Hardening details:
/// - Creates a fresh `AVAudioEngine` per session and tears it down completely on `stop()`,
///   preventing stale CoreAudio graph errors after AirPods/Bluetooth switches or sleep/wake.
/// - Reuses a pre-allocated output `AVAudioPCMBuffer` on `convertQueue` to avoid per-chunk heap churn.
/// - Supports Float32, Int16, and Int32 hardware formats (including Bluetooth HFP headsets).
public final class AudioCaptureEngine: @unchecked Sendable {
    public struct Chunk: Sendable {
        public let samples16k: [Float]
        /// Normalized RMS loudness in `[0, 1]` for live waveform visualization.
        public let level: Float
    }

    public enum CaptureError: Error, LocalizedError {
        case invalidInputFormat
        case converterCreationFailed
        case engineStartFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidInputFormat:
                return "No se encontró un micrófono activo con formato de audio válido."
            case .converterCreationFailed:
                return "No se pudo inicializar el conversor de audio a 16 kHz mono."
            case .engineStartFailed(let msg):
                return "No se pudo iniciar la captura de micrófono: \(msg)"
            }
        }
    }

    private let convertQueue = DispatchQueue(label: "com.myvoice.audio.convert", qos: .userInteractive)
    private let stateLock = NSLock()
    private var engine: AVAudioEngine?
    private var isRunning = false

    // Accessed exclusively on `convertQueue`:
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var reusableOutBuffer: AVAudioPCMBuffer?
    // 1st-order ~80 Hz high-pass filter state (removes DC offset, fan/AC hum, and table/TV bass rumble).
    private var hpPrevIn: Float = 0
    private var hpPrevOut: Float = 0

    public init() {}

    /// Starts capturing from `preferredDeviceID` (or the default macOS input device when `nil`)
    /// and delivers 16 kHz mono chunks on `convertQueue`.
    public func start(
        preferredDeviceID: AudioDeviceID? = nil,
        onChunk: @escaping @Sendable (Chunk) -> Void
    ) throws {
        let alreadyRunning = stateLock.withLock { isRunning }
        if alreadyRunning { return }

        let freshEngine = AVAudioEngine()
        let inputNode = freshEngine.inputNode

        if var deviceID = preferredDeviceID, deviceID != 0, let audioUnit = inputNode.audioUnit {
            _ = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw CaptureError.invalidInputFormat
        }

        guard let dstFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(tinyASRSampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw CaptureError.converterCreationFailed
        }

        guard let audioConverter = AVAudioConverter(from: hwFormat, to: dstFormat) else {
            throw CaptureError.converterCreationFailed
        }

        let initialOutCapacity = AVAudioFrameCount(max(4096, ceil(4096.0 * (dstFormat.sampleRate / hwFormat.sampleRate)) + 512))
        let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: initialOutCapacity)

        convertQueue.sync {
            self.converter = audioConverter
            self.targetFormat = dstFormat
            self.reusableOutBuffer = outBuf
            self.hpPrevIn = 0
            self.hpPrevOut = 0
        }

        // ~42 ms buffers at 48 kHz give buttery 60 fps waveform responsiveness without overloading ASR.
        let tapFrames: AVAudioFrameCount = 2048
        let queue = convertQueue

        struct OwnedPCMBuffer: @unchecked Sendable {
            let buffer: AVAudioPCMBuffer
        }

        inputNode.installTap(onBus: 0, bufferSize: tapFrames, format: hwFormat) { [weak self] buffer, _ in
            guard let self else { return }
            guard let copied = Self.copyBuffer(buffer) else { return }
            let owned = OwnedPCMBuffer(buffer: copied)
            queue.async { [weak self] in
                guard let self else { return }
                let stillActive = self.stateLock.withLock { self.isRunning }
                guard stillActive else { return }
                guard let samples = self.convertTo16kMono(owned.buffer), !samples.isEmpty else { return }
                let level = Self.computeNormalizedLevel(samples)
                onChunk(Chunk(samples16k: samples, level: level))
            }
        }

        freshEngine.prepare()
        do {
            try freshEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            freshEngine.reset()
            convertQueue.sync {
                self.converter = nil
                self.targetFormat = nil
                self.reusableOutBuffer = nil
            }
            throw CaptureError.engineStartFailed(error.localizedDescription)
        }

        stateLock.withLock {
            self.engine = freshEngine
            self.isRunning = true
        }
    }

    public func stop() {
        let activeEngine: AVAudioEngine? = stateLock.withLock {
            guard isRunning else { return nil }
            isRunning = false
            let current = engine
            engine = nil
            return current
        }
        guard let activeEngine else { return }

        activeEngine.inputNode.removeTap(onBus: 0)
        activeEngine.stop()
        activeEngine.reset()

        // Release converter buffers asynchronously so stop() never stalls the main UI thread.
        convertQueue.async { [weak self] in
            guard let self else { return }
            let restarted = self.stateLock.withLock { self.isRunning }
            guard !restarted else { return }
            self.converter = nil
            self.targetFormat = nil
            self.reusableOutBuffer = nil
        }
    }

    deinit {
        stop()
    }

    private func convertTo16kMono(_ input: AVAudioPCMBuffer) -> [Float]? {
        guard let converter, let targetFormat else { return nil }
        let ratio = targetFormat.sampleRate / max(1.0, input.format.sampleRate)
        let requiredCapacity = AVAudioFrameCount(max(512, ceil(Double(input.frameLength) * ratio) + 64))

        if reusableOutBuffer == nil || (reusableOutBuffer?.frameCapacity ?? 0) < requiredCapacity {
            reusableOutBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: requiredCapacity)
        }
        guard let outBuffer = reusableOutBuffer else { return nil }
        outBuffer.frameLength = 0

        final class SingleShotInput: @unchecked Sendable {
            let buffer: AVAudioPCMBuffer
            var consumed = false
            init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let holder = SingleShotInput(input)

        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if holder.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            holder.consumed = true
            outStatus.pointee = .haveData
            return holder.buffer
        }

        guard error == nil, outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] else {
            return nil
        }
        var samples = Array(UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
        applyHighPass80Hz(&samples)
        return samples
    }

    /// 1st-order high-pass filter (~80 Hz at 16 kHz, alpha ≈ 0.969) to strip DC offset and low-frequency rumble
    /// without introducing latency or macOS VoiceProcessing audio ducking.
    private func applyHighPass80Hz(_ samples: inout [Float]) {
        let alpha: Float = 0.969
        var prevIn = hpPrevIn
        var prevOut = hpPrevOut
        for i in 0..<samples.count {
            let x = samples[i]
            let y = alpha * (prevOut + x - prevIn)
            samples[i] = y
            prevIn = x
            prevOut = y
        }
        hpPrevIn = prevIn
        hpPrevOut = prevOut
    }

    private static func copyBuffer(_ src: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard src.frameLength > 0,
              let dst = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: src.frameLength) else {
            return nil
        }
        dst.frameLength = src.frameLength
        let frames = Int(src.frameLength)
        let channels = Int(src.format.channelCount)

        if let srcFloats = src.floatChannelData, let dstFloats = dst.floatChannelData {
            if src.format.isInterleaved {
                memcpy(dstFloats[0], srcFloats[0], frames * channels * MemoryLayout<Float>.size)
            } else {
                for ch in 0..<channels {
                    memcpy(dstFloats[ch], srcFloats[ch], frames * MemoryLayout<Float>.size)
                }
            }
            return dst
        }

        if let srcInt16 = src.int16ChannelData, let dstInt16 = dst.int16ChannelData {
            if src.format.isInterleaved {
                memcpy(dstInt16[0], srcInt16[0], frames * channels * MemoryLayout<Int16>.size)
            } else {
                for ch in 0..<channels {
                    memcpy(dstInt16[ch], srcInt16[ch], frames * MemoryLayout<Int16>.size)
                }
            }
            return dst
        }

        if let srcInt32 = src.int32ChannelData, let dstInt32 = dst.int32ChannelData {
            if src.format.isInterleaved {
                memcpy(dstInt32[0], srcInt32[0], frames * channels * MemoryLayout<Int32>.size)
            } else {
                for ch in 0..<channels {
                    memcpy(dstInt32[ch], srcInt32[ch], frames * MemoryLayout<Int32>.size)
                }
            }
            return dst
        }

        return nil
    }

    /// Computes a visually responsive `[0, 1]` level from 16 kHz Float32 PCM samples
    /// using a gentle perceptual curve so both quiet speech and louder emphasis animate smoothly.
    public static func computeNormalizedLevel(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        let rms = sqrt(sumSq / Float(samples.count))
        let floored = max(0.0, rms - 0.004)
        let normalized = min(1.0, pow(floored * 7.5, 0.72))
        return normalized
    }
}
