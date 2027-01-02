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
/// - Gives each session its own `PCMPipeline`, so stopping can drain the last words without racing a new session.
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

    private struct ActiveCapture: @unchecked Sendable {
        let engine: AVAudioEngine
        let pipeline: PCMPipeline

        func tearDown() {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
        }
    }

    private let convertQueue = DispatchQueue(label: "com.myvoice.audio.convert", qos: .userInteractive)
    private let stateLock = NSLock()
    private var active: ActiveCapture?

    public init() {}

    /// Starts capturing from `preferredDeviceID` (or the default macOS input device when `nil`)
    /// and delivers 16 kHz mono chunks on `convertQueue`.
    public func start(
        preferredDeviceID: AudioDeviceID? = nil,
        onChunk: @escaping @Sendable (Chunk) -> Void
    ) throws {
        let alreadyRunning = stateLock.withLock { active != nil }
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
        guard let pipeline = PCMPipeline(inputFormat: hwFormat, onChunk: onChunk) else {
            throw CaptureError.converterCreationFailed
        }

        // ~42 ms buffers at 48 kHz give buttery 60 fps waveform responsiveness without overloading ASR.
        let tapFrames: AVAudioFrameCount = 2048
        let queue = convertQueue

        struct OwnedPCMBuffer: @unchecked Sendable {
            let buffer: AVAudioPCMBuffer
        }

        inputNode.installTap(onBus: 0, bufferSize: tapFrames, format: hwFormat) { buffer, _ in
            guard let copied = Self.copyBuffer(buffer) else { return }
            pipeline.noteBufferDuration(Double(copied.frameLength) / hwFormat.sampleRate)
            let owned = OwnedPCMBuffer(buffer: copied)
            queue.async { pipeline.process(owned.buffer) }
        }

        freshEngine.prepare()
        do {
            try freshEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            freshEngine.reset()
            throw CaptureError.engineStartFailed(error.localizedDescription)
        }

        stateLock.withLock { active = ActiveCapture(engine: freshEngine, pipeline: pipeline) }
    }

    /// Stops immediately and discards audio that was not delivered yet (cancel / quit).
    public func stop() {
        guard let capture = takeActive() else { return }
        capture.pipeline.discard()
        capture.tearDown()
    }

    /// Stops without losing the last syllable: keeps listening just long enough for the microphone buffer
    /// being filled right now to arrive, converts everything pending, and only then calls `completion`.
    /// No chunk is delivered after `completion`, which runs on an internal queue.
    public func finish(completion: @escaping @Sendable () -> Void) {
        guard let capture = takeActive() else {
            completion()
            return
        }
        let queue = convertQueue
        DispatchQueue.main.asyncAfter(deadline: .now() + capture.pipeline.tailSeconds) {
            capture.tearDown()
            queue.async {
                capture.pipeline.flush()
                completion()
            }
        }
    }

    private func takeActive() -> ActiveCapture? {
        stateLock.withLock {
            defer { active = nil }
            return active
        }
    }

    deinit {
        stop()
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
