import Foundation
import Testing
@testable import TinyASRSwift

private let workspaceRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // TinyASRSwiftTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // TinyASRSwift
    .deletingLastPathComponent() // My-WSP

private let devModelsDir = workspaceRoot.appendingPathComponent("tinyasr/models", isDirectory: true)

@Suite("TinyASRSwift")
struct TinyASRSwiftTests {

    @Test("Formatter joins words, punctuation, paragraphs, timestamps, and SRT")
    func formatterOutputs() {
        let words: [TinyASRWord] = [
            TinyASRWord(text: "Hola", start: 0.10, end: 0.40),
            TinyASRWord(text: ",", start: 0.40, end: 0.42, join: true),
            TinyASRWord(text: "mundo.", start: 0.50, end: 0.95),
            TinyASRWord(text: "\n\n", start: 1.00, end: 1.00, join: true),
            TinyASRWord(text: "Segundo", start: 1.50, end: 2.00),
            TinyASRWord(text: "párrafo.", start: 2.05, end: 2.60),
            TinyASRWord(text: "Tercera", start: 2.70, end: 3.10, join: true),
        ]

        let plain = TinyASRFormatter.format(words, as: .plainText)
        #expect(plain == "Hola, mundo.\n\nSegundo párrafo. Tercera")

        // Verify glued-boundary repair preserves decimals, filenames, and acronyms
        let glued = [TinyASRWord(text: "Reindo...Otra", start: 0, end: 1),
                     TinyASRWord(text: "situación.Buscará", start: 1, end: 2),
                     TinyASRWord(text: "v1.5", start: 2, end: 3),
                     TinyASRWord(text: "main.swift", start: 3, end: 4),
                     TinyASRWord(text: "U.S.A.", start: 4, end: 5)]
        #expect(TinyASRFormatter.joinWords(glued) == "Reindo... Otra situación. Buscará v1.5 main.swift U.S.A.")

        let ts = TinyASRFormatter.format(words, as: .timestamps)
        #expect(ts.contains("[00:00] Hola, mundo."))
        #expect(ts.contains("[00:01] Segundo párrafo. Tercera"))

        let srt = TinyASRFormatter.format(words, as: .srt)
        #expect(srt.contains("1\n00:00:00,100 --> 00:00:00,950\nHola, mundo."))
        #expect(srt.contains("2\n00:00:01,500 --> 00:00:03,100\nSegundo párrafo. Tercera"))
    }

    @Test("Models inside the app are used only when the shared ones are missing")
    func bundledModelsFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Test.app", isDirectory: true)
        let bundled = app.appendingPathComponent("Contents/Resources/Models", isDirectory: true)
        let shared = TinyASRModelStore(directory: root.appendingPathComponent("shared", isDirectory: true))
        for directory in [bundled, shared.directory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let bundle = try #require(Bundle(url: app))
        func chosen() -> String { TinyASRModelStore.sharedOrBundled(shared: shared, bundle: bundle).directory.lastPathComponent }
        func install(in directory: URL) throws {
            for name in ["en-es-it-pt.tzf", "silero_vad.onnx"] { try Data().write(to: directory.appendingPathComponent(name)) }
        }

        #expect(chosen() == "shared") // Neither has models: errors must point to the shared folder.
        try install(in: bundled)
        #expect(chosen() == "Models")
        try install(in: shared.directory)
        #expect(chosen() == "shared")
    }

    @Test("Model loads from disk with Apple GCD and rejects invalid language arguments")
    func modelLoadingAndValidation() throws {
        let store = TinyASRModelStore(directory: devModelsDir)
        let pack = try store.resolvePack(named: "en-es-it-pt")
        let model = try TinyASRModel(pack: pack)

        #expect(TinyASRModel.libraryVersion == 10)
        #expect(model.languages == ["en", "es", "it", "pt"])
        #expect(model.hasParagraphModel == true)
        #expect(model.threadCount >= 1)

        // API v10 requires exactly one language per recognition
        #expect(throws: TinyASRError.self) {
            _ = try TinyASRFileTranscriber(model: model, language: "")
        }
        #expect(throws: TinyASRError.self) {
            _ = try TinyASRFileTranscriber(model: model, language: "en,es")
        }
        #expect(throws: TinyASRError.self) {
            _ = try TinyASRSession(model: model, language: "en,es")
        }
    }

    @Test("Native CoreAudio decode (no ffmpeg) + file transcription + Context Biasing on optional M4A")
    func nativeM4ATranscriptionAndContext() throws {
        guard let envPath = ProcessInfo.processInfo.environment["TINYASR_TEST_M4A"],
              !envPath.isEmpty else { return }
        let sampleURL = URL(fileURLWithPath: envPath)
        guard FileManager.default.fileExists(atPath: sampleURL.path) else { return }

        let store = TinyASRModelStore(directory: devModelsDir)
        let pack = try store.resolvePack(named: "en-es-it-pt")
        let model = try TinyASRModel(pack: pack)
        let detector = try TinyASRLanguageDetector(pack: pack)

        // Decode using AVAudioFile directly (no ffmpeg)
        let pcm = try TinyASRAudioDecoder.decodeWithAVAudioFile(url: sampleURL)
        #expect(pcm.count > tinyASRSampleRate)

        let detected = detector.detect(pcm16k: pcm, candidates: model.languages)
        #expect(detected != nil)

        let opts = TinyASRFileTranscriber.Options(
            beam: 4,
            context: TinyASRContext(phrases: ["PDF", "Excel"]),
            leadSilenceMs: 300
        )
        let result = try TinyASRFileTranscriber.transcribe(pcm16k: pcm, model: model, language: detected?.language ?? "es", options: opts)
        let text = result.formatted(as: .plainText)
        let srt = result.formatted(as: .srt)

        #expect(!text.isEmpty)
        #expect(srt.contains("-->"))
        #expect(result.words.allSatisfy { $0.start >= 0 && $0.end >= $0.start })
    }

    @Test("Opus file transcription with auto language detection and timestamps (optional)")
    func opusTranscription() throws {
        guard let envPath = ProcessInfo.processInfo.environment["TINYASR_TEST_OPUS"],
              !envPath.isEmpty else { return }
        let sampleURL = URL(fileURLWithPath: envPath)
        guard FileManager.default.fileExists(atPath: sampleURL.path) else { return }

        let store = TinyASRModelStore(directory: devModelsDir)
        let pack = try store.resolvePack(named: "en-es-it-pt")
        let model = try TinyASRModel(pack: pack)
        let detector = try TinyASRLanguageDetector(pack: pack)

        let result = try TinyASRFileTranscriber.transcribeFile(
            at: sampleURL,
            model: model,
            language: nil,
            detector: detector
        )
        let text = result.formatted(as: .plainText)
        #expect(!text.isEmpty)
        #expect(result.words.allSatisfy { $0.start >= 0 && $0.end >= $0.start })
    }

    @Test("Live streaming session handles silence and chunked PCM lifecycle cleanly")
    func liveStreamingSessionLifecycle() throws {
        guard FileManager.default.fileExists(atPath: devModelsDir.appendingPathComponent("en-es-it-pt.tzf").path) else {
            return
        }
        let store = TinyASRModelStore(directory: devModelsDir)
        let pack = try store.resolvePack(named: "en-es-it-pt")
        let model = try TinyASRModel(pack: pack)

        let session = try TinyASRSession(
            model: model,
            language: "es",
            options: .init(beam: 4, context: TinyASRContext(phrases: ["My-Voice", "MandaLemon", "TinyASR"]))
        )

        // Feed 1.6 seconds of digital silence in 160 ms chunks; verifies clean push/finish without hallucination.
        let chunk = [Float](repeating: 0, count: tinyASRSampleRate / 100 * 16)
        for _ in 0..<10 {
            _ = session.push(chunk)
        }
        _ = session.finish()

        #expect(session.elapsedAudioSeconds >= 1.5)
        #expect(session.committedText.isEmpty)
    }
}
