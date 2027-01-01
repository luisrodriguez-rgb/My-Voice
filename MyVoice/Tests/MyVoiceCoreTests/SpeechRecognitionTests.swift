import Foundation
import Testing
import TinyASRSwift
@testable import MyVoiceCore

@Suite("Speech recognition", .enabled(if: TestRequirements.speech, "Requires the TinyASR models and es/en system voices"))
struct SpeechRecognitionTests {
    /// Share of words that are wrong, missing or extra (word error rate), ignoring case and punctuation.
    static func wordErrorRate(_ actual: [String], expected: [String]) -> Double {
        var row = Array(0...actual.count)
        for (i, word) in expected.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, other) in actual.enumerated() {
                let substitution = diagonal + (word == other ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(substitution, row[j] + 1, diagonal + 1)
            }
        }
        return Double(row[actual.count]) / Double(max(1, expected.count))
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    @Test("Dictated sentences are recognized from the first word to the last", arguments: [
        ("es", "Mañana reviso el contrato con el equipo de ventas y después preparo la presentación para el cliente"),
        ("en", "Tomorrow I will review the contract with the sales team and prepare the presentation for the client"),
    ])
    func dictation(language: String, sentence: String) async throws {
        let speech = try SpeechSynthesizer.pcm16k(sentence, language: language)
        try #require(!speech.isEmpty)
        let (coordinator, _) = makeTestCoordinator { $0.language = language }
        let failures = Recorder<String>()

        // As in the app: the microphone is already delivering ~100 ms chunks while the model loads.
        coordinator.beginSession { if case .failure(let error) = $0 { failures.add(error.localizedDescription) } }
        for start in stride(from: 0, to: speech.count, by: 1_600) {
            let chunk = Array(speech[start..<min(start + 1_600, speech.count)])
            coordinator.feedAudio(chunk, level: AudioCaptureEngine.computeNormalizedLevel(chunk))
        }
        let text = await finishSession(coordinator)

        #expect(failures.values.isEmpty, "\(failures.values)")
        let actual = Self.words(text), expected = Self.words(sentence)
        #expect(actual.first == expected.first, "\(text)")
        #expect(actual.last == expected.last, "\(text)")
        #expect(Self.wordErrorRate(actual, expected: expected) <= 0.15, "\(text)")
    }

    @Test("Word error rate counts substitutions, omissions and insertions")
    func errorRateMetric() {
        let expected = ["a", "b", "c", "d"]
        #expect(Self.wordErrorRate(expected, expected: expected) == 0)
        #expect(Self.wordErrorRate(["a", "x", "c", "d"], expected: expected) == 0.25)
        #expect(Self.wordErrorRate(["a", "b", "c"], expected: expected) == 0.25)
        #expect(Self.wordErrorRate(["a", "b", "b", "c", "d"], expected: expected) == 0.25)
        #expect(Self.wordErrorRate([], expected: expected) == 1)
    }
}
