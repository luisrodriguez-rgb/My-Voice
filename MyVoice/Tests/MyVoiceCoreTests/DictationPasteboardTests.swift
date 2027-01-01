import AppKit
import Testing
@testable import MyVoiceCore

@MainActor
@Suite("Dictation pasteboard")
struct DictationPasteboardTests {
    private func withPasteboard(_ body: (NSPasteboard) -> Void) {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        body(pb)
    }

    @Test("Text in transit is marked for clipboard managers and the previous contents come back")
    func roundTrip() {
        withPasteboard { pb in
            pb.clearContents()
            pb.setString("lo que tenía copiado", forType: .string)
            let previous = DictationPasteboard.snapshot(pb)

            let count = DictationPasteboard.write("dictado privado", to: pb, inTransit: true)
            #expect(pb.string(forType: .string) == "dictado privado")
            #expect(pb.types?.contains(DictationPasteboard.transientType) == true)
            #expect(pb.types?.contains(DictationPasteboard.concealedType) == true)

            DictationPasteboard.restore(previous, to: pb, ifUnchangedSince: count)
            #expect(pb.string(forType: .string) == "lo que tenía copiado")
            #expect(pb.types?.contains(DictationPasteboard.transientType) == false)
        }
    }

    @Test("An empty clipboard is left empty instead of keeping the dictation")
    func emptyClipboard() {
        withPasteboard { pb in
            pb.clearContents()
            let previous = DictationPasteboard.snapshot(pb)
            let count = DictationPasteboard.write("dictado privado", to: pb, inTransit: true)
            DictationPasteboard.restore(previous, to: pb, ifUnchangedSince: count)
            #expect(pb.string(forType: .string) == nil)
        }
    }

    @Test("Something copied right after the dictation is never overwritten")
    func newerCopyWins() {
        withPasteboard { pb in
            pb.clearContents()
            pb.setString("viejo", forType: .string)
            let previous = DictationPasteboard.snapshot(pb)
            let count = DictationPasteboard.write("dictado", to: pb, inTransit: true)
            pb.clearContents()
            pb.setString("nuevo", forType: .string)
            DictationPasteboard.restore(previous, to: pb, ifUnchangedSince: count)
            #expect(pb.string(forType: .string) == "nuevo")
        }
    }

    @Test("Oversized contents are reported instead of silently lost")
    func oversized() {
        withPasteboard { pb in
            pb.clearContents()
            pb.setString(String(repeating: "x", count: 100), forType: .string)
            guard case .tooLarge = DictationPasteboard.snapshot(pb, maxBytes: 50) else {
                Issue.record("expected .tooLarge")
                return
            }
        }
    }
}
