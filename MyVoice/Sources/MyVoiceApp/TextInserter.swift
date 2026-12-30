import ApplicationServices
import Cocoa
import MyVoiceCore

/// Inserts transcribed text directly at the active macOS cursor across any application.
///
/// Strategy:
/// 1. Saves the user's current `NSPasteboard` items.
/// 2. Places the transcribed text on the pasteboard.
/// 3. If Accessibility permission is granted, synthesizes `⌘V` (`CGEvent`) into the frontmost app
///    and restores the original clipboard after 250 ms.
/// 4. If Accessibility is not granted yet, keeps the text on the clipboard so the user can press `⌘V`.
struct MacCursorDestination: TextOutputDestination {
    let displayName: String = "Cursor de macOS"

    static var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    @MainActor
    static func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    func deliver(_ text: String) -> TextDeliveryOutcome {
        guard !text.isEmpty else { return .empty }

        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        guard Self.isAccessibilityGranted else {
            return .copiedToClipboard(reason: "Activa Accesibilidad (o desactiva/reactiva My-Voice) — texto copiado en portapapeles.")
        }

        // Wait briefly for any physical trigger modifiers (⌘/⌥/⌃) to be released before posting ⌘V,
        // so stopping with ⌘+⌘ or ⌥+⌥ never collides with the synthetic paste.
        waitForModifiersReleased(attemptsRemaining: 12) {
            self.sendCommandV()

            // Restore the user's previous clipboard after Electron/native apps finish reading Cmd+V.
            if !savedItems.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                    let pb = NSPasteboard.general
                    guard pb.changeCount == injectedChangeCount else { return }
                    self.restorePasteboard(pb, items: savedItems)
                }
            }
        }

        return .inserted
    }

    @MainActor
    private func waitForModifiersReleased(attemptsRemaining: Int, completion: @escaping @MainActor () -> Void) {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let held = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        if held.isEmpty || attemptsRemaining <= 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                completion()
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
                self.waitForModifiersReleased(attemptsRemaining: attemptsRemaining - 1, completion: completion)
            }
        }
    }

    @MainActor
    private func sendCommandV() {
        // Use .privateState so physically held hotkey modifiers (Ctrl/Option from ⌃⌥Space)
        // never bleed into our synthetic ⌘V event!
        let source = CGEventSource(stateID: .privateState)
        let cmdKeyCode: CGKeyCode = 55 // kVK_Command
        let vKeyCode: CGKeyCode = 9    // kVK_ANSI_V

        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: false) else {
            return
        }

        cmdDown.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        cmdUp.flags = []

        cmdDown.post(tap: .cghidEventTap)
        vDown.post(tap: .cghidEventTap)
        vUp.post(tap: .cghidEventTap)
        cmdUp.post(tap: .cghidEventTap)
    }

    private func snapshotPasteboard(_ pb: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        guard let items = pb.pasteboardItems else { return [] }
        // Guard against copying huge 50 MB+ images/files into RAM during quick dictation.
        let maxTotalBytes = 4 * 1024 * 1024
        var accumulated = 0
        var result: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in items {
            var entries: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { continue }
                accumulated += data.count
                if accumulated > maxTotalBytes {
                    return []
                }
                entries.append((type, data))
            }
            if !entries.isEmpty {
                result.append(entries)
            }
        }
        return result
    }

    private func restorePasteboard(_ pb: NSPasteboard, items: [[(NSPasteboard.PasteboardType, Data)]]) {
        pb.clearContents()
        let restored: [NSPasteboardItem] = items.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries {
                item.setData(data, forType: type)
            }
            return item
        }
        pb.writeObjects(restored)
    }
}
