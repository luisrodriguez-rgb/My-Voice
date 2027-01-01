import AVFoundation
import Foundation
import Testing
import TinyASRSwift
@testable import MyVoiceCore

@Suite("File transcription", .enabled(if: TestRequirements.speech, "Requires the TinyASR models and es/en system voices"))
struct FileTranscriptionTests {
    /// Writes `pcm` (16 kHz mono) as AAC in a temporary `.m4a`, the format of Voice Memos recordings.
    private func withM4A(_ pcm: [Float], _ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeM4A(pcm, to: url)
        try await body(url)
    }

    private func writeM4A(_ pcm: [Float], to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
        ])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(pcm.count)))
        buffer.frameLength = AVAudioFrameCount(pcm.count)
        pcm.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: pcm.count) }
        try file.write(from: buffer)
    }

    @Test("The language is detected from the file, not taken from Preferences")
    func detectsLanguage() async throws {
        let sentence = "Tomorrow I will review the contract with the sales team and prepare the presentation for the client"
        try await withM4A(SpeechSynthesizer.pcm16k(sentence, language: "en")) { url in
            let progress = Recorder<FileTranscription.Progress>()
            let result = try await FileTranscription.transcribe(url, settings: DictationSettings(language: "es")) { progress.add($0) }

            let text = result.formatted(as: .plainText)
            #expect(result.language == "en")
            #expect(SpeechRecognitionTests.wordErrorRate(SpeechRecognitionTests.words(text), expected: SpeechRecognitionTests.words(sentence)) <= 0.15, "\(text)")
            #expect(progress.values.first == .preparing)
            #expect(progress.values.last == .transcribing(1))
        }
    }

    @Test("A file without speech gives an empty result instead of an error")
    func silence() async throws {
        try await withM4A([Float](repeating: 0, count: 48_000)) { url in
            let result = try await FileTranscription.transcribe(url, settings: DictationSettings())
            #expect(result.words.isEmpty)
        }
    }

    @Test("Cancelling stops the work and reports it as a cancellation")
    func cancellation() async throws {
        let sentence = try SpeechSynthesizer.pcm16k("Mañana reviso el contrato con el equipo de ventas", language: "es")
        let long = Array(repeatElement(sentence, count: 200).joined())
        try await withM4A(long) { url in
            let (started, continuation) = AsyncStream<Void>.makeStream()
            let task = Task {
                try await FileTranscription.transcribe(url, settings: DictationSettings()) {
                    if case .transcribing(let fraction) = $0, fraction > 0 { continuation.yield() }
                }
            }
            for await _ in started { break }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    @Test("Unreadable files and missing models give a clear message")
    func failures() async throws {
        let notAudio = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: notAudio) }
        try Data("esto no es audio".utf8).write(to: notAudio)
        await #expect(throws: FileTranscription.Failure.unreadable(fileName: notAudio.lastPathComponent)) {
            try await FileTranscription.transcribe(notAudio, settings: DictationSettings())
        }

        let emptyStore = TinyASRModelStore(directory: URL(fileURLWithPath: "/var/empty"))
        try await withM4A([Float](repeating: 0, count: 16_000)) { url in
            await #expect(throws: FileTranscription.Failure.modelsMissing) {
                try await FileTranscription.transcribe(url, settings: DictationSettings(), modelStore: emptyStore)
            }
        }
    }
}
