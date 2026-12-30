import Foundation
import Testing
import TinyASRSwift
@testable import MyVoiceCore

@Suite("MyVoiceCore")
struct DictationCoreTests {

    @Test("Settings store persists personal dictionary and builds TinyASRContext")
    func settingsAndContext() {
        let suiteName = "com.myvoice.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DictationSettingsStore(defaults: defaults, key: "settings")
        #expect(store.current.language == "es")
        #expect(store.current.trigger == .bothCommands)
        #expect(store.current.personalDictionary.contains("MandaLemon"))

        let updated = store.update { s in
            s.language = "en"
            s.trigger = .bothOptions
            s.personalDictionary = ["MandaLemon", "  ", "Antigravity", "Bun"]
            s.appendTrailingSpace = true
        }
        #expect(updated.language == "en")
        #expect(updated.trigger == .bothOptions)

        let ctx = updated.buildContext()
        #expect(ctx?.title == "MandaLemon, Antigravity, Bun")

        let reloaded = DictationSettingsStore(defaults: defaults, key: "settings")
        #expect(reloaded.current.language == "en")
        #expect(reloaded.current.trigger == .bothOptions)
        #expect(reloaded.current.appendTrailingSpace == true)

        // Backward-compatible decoding of older settings JSON missing `trigger`
        let legacyJSON = #"{"language":"es","personalDictionary":["TinyASR"]}"#.data(using: .utf8)!
        let legacyDecoded = try! JSONDecoder().decode(DictationSettings.self, from: legacyJSON)
        #expect(legacyDecoded.trigger == .bothCommands)
        #expect(legacyDecoded.personalDictionary == ["TinyASR"])
    }

    @Test("DictationHistoryStore deduplicates and enforces max item cap")
    func historyStoreLimits() {
        let suiteName = "com.myvoice.tests.hist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let history = DictationHistoryStore(defaults: defaults, key: "hist", maxItems: 3)
        history.record("Uno")
        history.record("Dos")
        history.record("Tres")
        history.record("Dos") // moves to top without duplicating
        #expect(history.items.map(\.text) == ["Dos", "Tres", "Uno"])

        history.record("Cuatro")
        #expect(history.items.map(\.text) == ["Cuatro", "Dos", "Tres"])
    }

    @Test("AudioCaptureEngine RMS loudness stays in [0, 1]")
    func rmsLevelScaling() {
        #expect(AudioCaptureEngine.computeNormalizedLevel([]) == 0)
        #expect(AudioCaptureEngine.computeNormalizedLevel([Float](repeating: 0, count: 1000)) == 0)
        let speechLike = [Float](repeating: 0.08, count: 1000)
        let level = AudioCaptureEngine.computeNormalizedLevel(speechLike)
        #expect(level > 0.3 && level < 0.7)
        let loud = [Float](repeating: 0.9, count: 1000)
        #expect(AudioCaptureEngine.computeNormalizedLevel(loud) == 1.0)
    }

    @Test("DictationCoordinator runs streaming session with personal dictionary cleanly")
    func coordinatorEndToEndStreaming() async throws {
        guard (try? TinyASRModelStore.shared.resolvePack(named: "en-es-it-pt")) != nil else { return }

        let suiteName = "com.myvoice.tests.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = DictationSettingsStore(defaults: defaults, key: "settings")
        _ = settingsStore.update { s in
            s.language = "es"
            s.personalDictionary = ["My-Voice", "MandaLemon", "PDF", "Excel"]
            s.maxSessionSeconds = 120
            s.idleUnloadSeconds = 0
        }

        let coordinator = DictationCoordinator(modelStore: .shared, settingsStore: settingsStore)

        let started: Result<Void, Error> = await withCheckedContinuation { cont in
            coordinator.beginSession { res in cont.resume(returning: res) }
        }
        try started.get()

        let optionalAudioPath = ProcessInfo.processInfo.environment["MYVOICE_TEST_AUDIO"]
        let pcm: [Float]
        if let path = optionalAudioPath, FileManager.default.fileExists(atPath: path) {
            pcm = try TinyASRAudioDecoder.decodeToPCM16k(url: URL(fileURLWithPath: path))
        } else {
            // Deterministic 1.2s silence buffer when no external test audio is provided.
            pcm = [Float](repeating: 0, count: tinyASRSampleRate * 12 / 10)
        }

        let step = tinyASRSampleRate / 5 // 200 ms chunks
        var offset = 0
        while offset < pcm.count {
            let end = min(pcm.count, offset + step)
            let chunk = Array(pcm[offset..<end])
            let lvl = AudioCaptureEngine.computeNormalizedLevel(chunk)
            coordinator.feedAudio(chunk, level: lvl)
            offset = end
        }

        let finalText: String = await withCheckedContinuation { cont in
            coordinator.finishSession { text in cont.resume(returning: text) }
        }

        if optionalAudioPath != nil {
            #expect(!finalText.isEmpty)
        } else {
            #expect(finalText.isEmpty)
        }
    }
}
