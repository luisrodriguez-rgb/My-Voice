import Foundation
import TinyASRSwift
@testable import MyVoiceCore

/// Coordinator with throwaway settings that also records every snapshot it emits.
func makeTestCoordinator(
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

func finishSession(_ coordinator: DictationCoordinator) async -> String {
    await withCheckedContinuation { cont in coordinator.finishSession { cont.resume(returning: $0) } }
}
