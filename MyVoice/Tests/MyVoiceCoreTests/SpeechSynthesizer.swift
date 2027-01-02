import Foundation
import TinyASRSwift

/// Speaks text with a macOS voice straight into 16 kHz PCM: nothing is played and no microphone is opened.
///
/// Audio is generated on every run because Apple's licence does not allow publishing its voices in the repo.
enum SpeechSynthesizer {
    struct VoiceMissing: Error { let language: String }

    /// Only names without accents: `Process` decomposes them ("ó" becomes "o" + "´"), and macOS 26 then does not
    /// find "Mónica" and silently speaks with another voice.
    private static let clearVoices = ["es": "Paulina", "en": "Samantha"]

    static let allLanguagesAvailable = clearVoices.keys.allSatisfy { voice(for: $0) != nil }

    static func pcm16k(_ text: String, language: String) throws -> [Float] {
        guard let voice = voice(for: language) else { throw VoiceMissing(language: language) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try say(["-v", voice, "-o", url.path, "--data-format=LEI16@16000", text])
        return try TinyASRAudioDecoder.decodeToPCM16k(url: url)
    }

    private static func voice(for language: String) -> String? {
        // Depending on the system language, a line starts with "Paulina   es_MX" or "Paulina (Español (México)) es_MX".
        // Only known clear voices count: the list also has novelty ones that no recognizer understands.
        let installed = ((try? say(["-v", "?"])) ?? "").split(separator: "\n")
        return clearVoices[language].flatMap { voice in
            installed.contains { $0.hasPrefix("\(voice) ") && $0.contains(" \(language)_") } ? voice : nil
        }
    }

    private static func say(_ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
        return String(decoding: data, as: UTF8.self)
    }
}
