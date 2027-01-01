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
}
