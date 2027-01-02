import Foundation
import Testing
import TinyASRSwift
@testable import MyVoiceCore

@Suite("Dictation session audio", .enabled(if: TestRequirements.models, "Requires the shared TinyASR models"))
struct SessionAudioTests {
    @Test("A preloaded model is released after the idle limit even if nothing was dictated")
    func preloadedModelIsReleased() async throws {
        let (coordinator, snapshots) = makeTestCoordinator { $0.idleUnloadSeconds = 0.3 }
        await withCheckedContinuation { cont in coordinator.preloadModel { _ in cont.resume() } }
        try await Task.sleep(for: .seconds(1))
        coordinator.beginSession { _ in }
        _ = await finishSession(coordinator)
        #expect(snapshots.values.contains { $0.phase == .loadingModel })
    }

    @Test("Audio fed while the model is still loading is kept")
    func audioBeforeModelIsReady() async {
        let (coordinator, snapshots) = makeTestCoordinator()
        coordinator.beginSession { _ in }
        for _ in 0..<5 { coordinator.feedAudio([Float](repeating: 0, count: 3_200), level: 0) }
        _ = await finishSession(coordinator)

        let finalizing = snapshots.values.first { $0.phase == .finalizing }
        #expect(snapshots.values.contains { $0.phase == .loadingModel })
        #expect(finalizing?.elapsedSeconds == 1.0)
    }

    @Test("Audio from a cancelled session does not reach the next one")
    func cancelledAudioIsDropped() async {
        let (coordinator, snapshots) = makeTestCoordinator()
        coordinator.beginSession { _ in }
        coordinator.feedAudio([Float](repeating: 0, count: 16_000), level: 0)
        coordinator.cancelSession()
        coordinator.feedAudio([Float](repeating: 0, count: 16_000), level: 0)
        coordinator.beginSession { _ in }
        coordinator.feedAudio([Float](repeating: 0, count: 3_200), level: 0)
        _ = await finishSession(coordinator)
        #expect(snapshots.values.last { $0.phase == .finalizing }?.elapsedSeconds == 0.2)
    }

    @Test("A microphone that delivers nothing at all triggers the silence alert")
    func missingMicrophoneAlerts() async throws {
        let (coordinator, snapshots) = makeTestCoordinator()
        coordinator.beginSession { _ in }
        try await Task.sleep(for: .seconds(4.5))
        #expect(snapshots.values.contains { $0.isMicrophoneSilent })
        _ = await finishSession(coordinator)
    }

    @Test("A microphone unplugged mid-dictation triggers the alert, and it clears when audio returns")
    func unpluggedMicrophoneAlerts() async throws {
        let (coordinator, snapshots) = makeTestCoordinator()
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
        _ = await finishSession(coordinator)
    }
}
