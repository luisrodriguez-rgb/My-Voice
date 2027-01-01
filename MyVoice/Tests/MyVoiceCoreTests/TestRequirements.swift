import Foundation
import TinyASRSwift

/// Conditions for tests that need something installed on the Mac.
///
/// They are skipped on a machine without it, except when `MYVOICE_REQUIRE_ALL_TESTS` is set (CI): there a
/// missing model or voice must fail instead of passing without checking anything.
enum TestRequirements {
    private static let requireAll = ProcessInfo.processInfo.environment["MYVOICE_REQUIRE_ALL_TESTS"] != nil

    static let models = requireAll || (try? TinyASRModelStore.shared.resolvePack()) != nil
    static let speech = models && (requireAll || SpeechSynthesizer.allLanguagesAvailable)
}
