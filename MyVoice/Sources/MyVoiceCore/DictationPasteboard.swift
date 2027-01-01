import AppKit

/// Borrows an `NSPasteboard` just long enough to paste a dictation, keeping the text on this Mac.
///
/// - Dictated text is written with `.currentHostOnly`, so Universal Clipboard (Handoff) never offers it
///   to the user's other devices.
/// - While it is only in transit towards a synthetic `⌘V`, it also carries the nspasteboard.org
///   transient/concealed markers that clipboard managers honor to skip recording it.
@MainActor
public enum DictationPasteboard {
    public enum Snapshot {
        case empty
        case items([[(NSPasteboard.PasteboardType, Data)]])
        /// The previous contents exceed `maxSnapshotBytes` and cannot be restored.
        case tooLarge
    }

    public static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    public static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Large enough for full-screen Retina screenshots; the copy lives in RAM for about half a second.
    public nonisolated static let maxSnapshotBytes = 64 * 1024 * 1024

    public static func snapshot(_ pb: NSPasteboard, maxBytes: Int = maxSnapshotBytes) -> Snapshot {
        var accumulated = 0
        var result: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in pb.pasteboardItems ?? [] {
            var entries: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { continue }
                accumulated += data.count
                if accumulated > maxBytes { return .tooLarge }
                entries.append((type, data))
            }
            if !entries.isEmpty { result.append(entries) }
        }
        return result.isEmpty ? .empty : .items(result)
    }

    /// Writes dictated text for this Mac only and returns the resulting `changeCount`.
    /// - Parameter inTransit: `true` when the text is pasted right away and then removed;
    ///   `false` when it stays there for the user to paste manually.
    @discardableResult
    public static func write(_ text: String, to pb: NSPasteboard, inTransit: Bool) -> Int {
        pb.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if inTransit {
            item.setData(Data(), forType: transientType)
            item.setData(Data(), forType: concealedType)
        }
        pb.writeObjects([item])
        return pb.changeCount
    }

    /// Puts the previous contents back unless something else was copied since `changeCount`.
    public static func restore(_ snapshot: Snapshot, to pb: NSPasteboard, ifUnchangedSince changeCount: Int) {
        guard pb.changeCount == changeCount else { return }
        guard case .items(let items) = snapshot else {
            // Nothing to put back: at least do not leave the dictation behind.
            pb.clearContents()
            return
        }

        // A password manager's secret must not start syncing to other devices because we restored it.
        let isSecret = items.contains { entries in entries.contains { $0.0 == concealedType } }
        pb.prepareForNewContents(with: isSecret ? .currentHostOnly : [])
        pb.writeObjects(items.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        })
    }
}
