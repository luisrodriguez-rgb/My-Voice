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
        #expect(store.current.appearance == .glass)
        #expect(store.current.hudPosition == .bottomCenter)
        #expect(store.current.compactHUD == false)
        #expect(store.current.playHaptics == true)
        #expect(store.current.personalDictionary.contains("MandaLemon"))

        let updated = store.update { s in
            s.language = "en"
            s.trigger = .bothOptions
            s.appearance = .light
            s.hudPosition = .custom
            s.customHUDX = 0.72
            s.customHUDY = 0.18
            s.compactHUD = true
            s.playHaptics = false
            s.personalDictionary = ["MandaLemon", "  ", "Antigravity", "Bun"]
            s.appendTrailingSpace = true
        }
        #expect(updated.language == "en")
        #expect(updated.trigger == .bothOptions)
        #expect(updated.appearance == .light)
        #expect(updated.hudPosition == .custom)
        #expect(updated.compactHUD == true)
        #expect(updated.playHaptics == false)

        let ctx = updated.buildContext()
        #expect(ctx?.title == "MandaLemon, Antigravity, Bun")

        let reloaded = DictationSettingsStore(defaults: defaults, key: "settings")
        #expect(reloaded.current.language == "en")
        #expect(reloaded.current.trigger == .bothOptions)
        #expect(reloaded.current.appearance == .light)
        #expect(reloaded.current.hudPosition == .custom)
        #expect(reloaded.current.customHUDX == 0.72)
        #expect(reloaded.current.customHUDY == 0.18)
        #expect(reloaded.current.compactHUD == true)
        #expect(reloaded.current.playHaptics == false)
        #expect(reloaded.current.appendTrailingSpace == true)

        // Backward-compatible decoding of older settings JSON missing newer UI fields
        let legacyJSON = #"{"language":"es","personalDictionary":["TinyASR"]}"#.data(using: .utf8)!
        let legacyDecoded = try! JSONDecoder().decode(DictationSettings.self, from: legacyJSON)
        #expect(legacyDecoded.trigger == .bothCommands)
        #expect(legacyDecoded.appearance == .glass)
        #expect(legacyDecoded.hudPosition == .bottomCenter)
        #expect(legacyDecoded.compactHUD == false)
        #expect(legacyDecoded.playHaptics == true)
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

    @Test("CaretSpacingLogic prepends leading space only when needed and merges live context")
    func caretSpacingAndMergedContext() {
        #expect(CaretSpacingLogic.applyLeadingSpace(to: "Esto es", charBeforeCaret: "E") == " Esto es")
        #expect(CaretSpacingLogic.applyLeadingSpace(to: "Esto es", charBeforeCaret: ".") == " Esto es")
        #expect(CaretSpacingLogic.applyLeadingSpace(to: "Esto es", charBeforeCaret: " ") == "Esto es")
        #expect(CaretSpacingLogic.applyLeadingSpace(to: "Esto es", charBeforeCaret: "\n") == "Esto es")
        #expect(CaretSpacingLogic.applyLeadingSpace(to: "Esto es", charBeforeCaret: "(") == "Esto es")
        #expect(CaretSpacingLogic.applyLeadingSpace(to: ", claro", charBeforeCaret: "a") == ", claro")
        #expect(CaretSpacingLogic.applyLeadingSpace(to: "Hola", charBeforeCaret: nil) == "Hola")

        let ctx = CaretSpacingLogic.buildMergedContext(
            dictionary: ["My-Voice", "MandaLemon"],
            windowTitle: "My-WSP — TextInserter.swift",
            textBeforeCaret: "Revisando Cajibío Ortega en el contrato"
        )
        #expect(ctx?.title == "My-Voice, MandaLemon")
        #expect(ctx?.description == "My-WSP — TextInserter.swift")
        #expect(ctx?.caption == "Revisando Cajibío Ortega en el contrato")

        let noDictCtx = CaretSpacingLogic.buildMergedContext(
            dictionary: [],
            windowTitle: "WhatsApp",
            textBeforeCaret: "Hola Juan"
        )
        #expect(noDictCtx?.title == "WhatsApp")
        #expect(noDictCtx?.description == "Hola Juan")
    }

    @Test("MicrophoneCatalog avoids Bluetooth HFP by default and honors explicit selection")
    func microphoneSelectionRules() {
        let builtIn = MicrophoneDevice(id: 10, uid: "builtin-mic", name: "MacBook Air Microphone", isBuiltIn: true, isBluetooth: false, isSystemDefault: false)
        let airpods = MicrophoneDevice(id: 20, uid: "airpods-bt", name: "AirPods Pro", isBuiltIn: false, isBluetooth: true, isSystemDefault: true)
        let usbMic = MicrophoneDevice(id: 30, uid: "usb-mic", name: "Shure MV7", isBuiltIn: false, isBluetooth: false, isSystemDefault: false)
        let all = [builtIn, airpods, usbMic]

        // Automatic + avoidBluetooth=true -> picks built-in Mac mic over AirPods HFP
        #expect(MicrophoneCatalog.selectDevice(from: all, preferredUID: nil, avoidBluetooth: true)?.uid == "builtin-mic")
        // Automatic + avoidBluetooth=false -> respects system default (AirPods)
        #expect(MicrophoneCatalog.selectDevice(from: all, preferredUID: nil, avoidBluetooth: false)?.uid == "airpods-bt")
        // Explicit user choice always wins when connected
        #expect(MicrophoneCatalog.selectDevice(from: all, preferredUID: "usb-mic", avoidBluetooth: true)?.uid == "usb-mic")
        // Disconnected explicit choice gracefully falls back to automatic rule
        #expect(MicrophoneCatalog.selectDevice(from: all, preferredUID: "missing-uid", avoidBluetooth: true)?.uid == "builtin-mic")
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

    @Test("DictationCoordinator flags silent microphone after 3.2s and clears once audio arrives")
    func silentMicrophoneDetection() async throws {
        guard (try? TinyASRModelStore.shared.resolvePack(named: "en-es-it-pt")) != nil else { return }

        let suiteName = "com.myvoice.tests.silent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = DictationSettingsStore(defaults: defaults, key: "settings")
        let coordinator = DictationCoordinator(modelStore: .shared, settingsStore: settingsStore)

        final class FlagRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var sawSilent = false
            var clearedAfterVoice = false
            func record(_ snap: DictationSnapshot) {
                lock.withLock {
                    if snap.isMicrophoneSilent {
                        sawSilent = true
                    } else if sawSilent && snap.phase == .listening {
                        clearedAfterVoice = true
                    }
                }
            }
        }
        let recorder = FlagRecorder()
        coordinator.onSnapshot = { snap in recorder.record(snap) }

        let started: Result<Void, Error> = await withCheckedContinuation { cont in
            coordinator.beginSession { res in cont.resume(returning: res) }
        }
        try started.get()

        // Feed 3.6 seconds of pure silence (level = 0) -> should trigger `isMicrophoneSilent = true`.
        let silenceChunk = [Float](repeating: 0, count: tinyASRSampleRate / 2) // 0.5 s
        for _ in 0..<8 {
            coordinator.feedAudio(silenceChunk, level: 0)
        }
        try await Task.sleep(nanoseconds: 150_000_000)

        // Now feed an audible signal -> should clear `isMicrophoneSilent = false`.
        let audibleChunk = [Float](repeating: 0.08, count: tinyASRSampleRate / 5)
        coordinator.feedAudio(audibleChunk, level: AudioCaptureEngine.computeNormalizedLevel(audibleChunk))
        try await Task.sleep(nanoseconds: 150_000_000)

        let _: String = await withCheckedContinuation { cont in
            coordinator.finishSession { text in cont.resume(returning: text) }
        }

        #expect(recorder.sawSilent == true)
        #expect(recorder.clearedAfterVoice == true)
    }
}
