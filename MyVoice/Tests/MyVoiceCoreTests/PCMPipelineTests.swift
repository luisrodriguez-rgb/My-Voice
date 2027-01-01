import AVFoundation
import Foundation
import Testing
@testable import MyVoiceCore

@Suite("Audio capture pipeline")
struct PCMPipelineTests {
    private static let hardwareFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    private func toneBuffer(frames: AVAudioFrameCount = 2048) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: Self.hardwareFormat, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            buffer.floatChannelData![0][i] = 0.25 * sin(2 * .pi * 440 * Float(i) / 48_000)
        }
        return buffer
    }

    @Test("Flushing delivers every captured sample, including the resampler tail")
    func flushKeepsTheTail() throws {
        let chunks = Recorder<Int>()
        let pipeline = try #require(PCMPipeline(inputFormat: Self.hardwareFormat) { chunks.add($0.samples16k.count) })
        for _ in 0..<12 { pipeline.process(toneBuffer()) }

        let expected = 12 * 2048 / 3
        let beforeFlush = chunks.values.reduce(0, +)
        pipeline.flush()
        let afterFlush = chunks.values.reduce(0, +)

        #expect(beforeFlush < expected)
        #expect(abs(afterFlush - expected) <= 2, "got \(afterFlush) of \(expected)")
    }

    @Test("Discarding drops queued audio so a cancelled dictation never leaks into the next one")
    func discardDropsAudio() throws {
        let chunks = Recorder<Int>()
        let pipeline = try #require(PCMPipeline(inputFormat: Self.hardwareFormat) { chunks.add($0.samples16k.count) })
        pipeline.discard()
        pipeline.process(toneBuffer())
        pipeline.flush()
        #expect(chunks.values.isEmpty)
    }

    @Test("Tail capture covers one hardware buffer and stays imperceptible")
    func tailDuration() throws {
        let pipeline = try #require(PCMPipeline(inputFormat: Self.hardwareFormat) { _ in })
        pipeline.noteBufferDuration(0.043)
        #expect(pipeline.tailSeconds > 0.043 && pipeline.tailSeconds < 0.1)
        pipeline.noteBufferDuration(3)
        #expect(pipeline.tailSeconds == 0.25)
    }

    @Test("Finishing an idle engine completes instead of hanging the dictation")
    func finishWithoutCapture() async {
        await withCheckedContinuation { cont in
            AudioCaptureEngine().finish { cont.resume() }
        }
    }
}
