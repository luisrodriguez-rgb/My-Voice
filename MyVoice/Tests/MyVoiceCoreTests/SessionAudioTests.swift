import Foundation
import Testing
import TinyASRSwift
@testable import MyVoiceCore

private let modelsInstalled = (try? TinyASRModelStore.shared.resolvePack()) != nil

@Suite("Dictation session audio", .enabled(if: modelsInstalled, "Requires the shared TinyASR models"))
struct SessionAudioTests {
    private func makeCoordinator(
        _ configure: (inout DictationSettings) -> Void = { _ in }
    ) -> (DictationCoordinator, Recorder<DictationSnapshot>) {
        let store = DictationSettingsStore(defaults: UserDefaults(suiteName: "com.myvoice.tests.audio")!, key: UUID().uuidString)
        // `update` persists to disk; the store keeps its own copy, so the test domain can go right away.
        _ = store.update(configure)
        UserDefaults().removePersistentDomain(forName: "com.myvoice.tests.audio")
        let coordinator = DictationCoordinator(modelStore: .shared, settingsStore: store)
        let snapshots = Recorder<DictationSnapshot>()
        coordinator.onSnapshot = { snapshots.add($0) }
        return (coordinator, snapshots)
    }

    private func finish(_ coordinator: DictationCoordinator) async -> String {
        await withCheckedContinuation { cont in coordinator.finishSession { cont.resume(returning: $0) } }
    }

    @Test("A preloaded model is released after the idle limit even if nothing was dictated")
    func preloadedModelIsReleased() async throws {
        let (coordinator, snapshots) = makeCoordinator { $0.idleUnloadSeconds = 0.3 }
        await withCheckedContinuation { cont in coordinator.preloadModel { _ in cont.resume() } }
        try await Task.sleep(for: .seconds(1))
        coordinator.beginSession { _ in }
        _ = await finish(coordinator)
        #expect(snapshots.values.contains { $0.phase == .loadingModel })
    }

    @Test("Audio fed while the model is still loading is kept")
    func audioBeforeModelIsReady() async {
        let (coordinator, snapshots) = makeCoordinator()
        coordinator.beginSession { _ in }
        for _ in 0..<5 { coordinator.feedAudio([Float](repeating: 0, count: 3_200), level: 0) }
        _ = await finish(coordinator)

        let finalizing = snapshots.values.first { $0.phase == .finalizing }
        #expect(snapshots.values.contains { $0.phase == .loadingModel })
        #expect(finalizing?.elapsedSeconds == 1.0)
    }

    @Test("Audio from a cancelled session does not reach the next one")
    func cancelledAudioIsDropped() async {
        let (coordinator, snapshots) = makeCoordinator()
        coordinator.beginSession { _ in }
        coordinator.feedAudio([Float](repeating: 0, count: 16_000), level: 0)
        coordinator.cancelSession()
        coordinator.feedAudio([Float](repeating: 0, count: 16_000), level: 0)
        coordinator.beginSession { _ in }
        coordinator.feedAudio([Float](repeating: 0, count: 3_200), level: 0)
        _ = await finish(coordinator)
        #expect(snapshots.values.last { $0.phase == .finalizing }?.elapsedSeconds == 0.2)
    }

    @Test("A microphone that delivers nothing at all triggers the silence alert")
    func missingMicrophoneAlerts() async throws {
        let (coordinator, snapshots) = makeCoordinator()
        coordinator.beginSession { _ in }
        try await Task.sleep(for: .seconds(4.5))
        #expect(snapshots.values.contains { $0.isMicrophoneSilent })
        _ = await finish(coordinator)
    }

    @Test("A microphone unplugged mid-dictation triggers the alert, and it clears when audio returns")
    func unpluggedMicrophoneAlerts() async throws {
        let (coordinator, snapshots) = makeCoordinator()
        let voice = [Float](repeating: 0.08, count: 3_200)
        coordinator.beginSession { _ in }
        coordinator.feedAudio(voice, level: 0.5)
        try await Task.sleep(for: .seconds(1))
        #expect(!snapshots.values.contains { $0.isMicrophoneSilent })

        try await Task.sleep(for: .seconds(2.5))
        #expect(snapshots.values.last?.isMicrophoneSilent == true)

        coordinator.feedAudio(voice, level: 0.5)
        try await Task.sleep(for: .seconds(0.4))
        #expect(snapshots.values.last?.isMicrophoneSilent == false)
        _ = await finish(coordinator)
    }
}
