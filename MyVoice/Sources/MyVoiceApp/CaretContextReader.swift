import ApplicationServices
import Cocoa
import MyVoiceCore

/// Reads safe contextual hints from the frontmost macOS application via Accessibility:
/// - Focused window title (for automatic Context Biasing)
/// - Up to 500 characters before the caret (skipping password / secure text fields)
/// - The immediate character before the caret (for smart leading space before pasting)
@MainActor
enum CaretContextReader {
    /// With `readsWindowText` off (the user disabled automatic context), the window title and the previous text
    /// are never read: only the last characters before the caret, needed to decide on a leading space.
    static func captureFrontmostContext(readsWindowText: Bool, maxChars: Int = 500) -> LiveCaretContext {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication else {
            return LiveCaretContext()
        }
        let pid = frontApp.processIdentifier
        guard pid > 0, pid != getpid() else { return LiveCaretContext() }

        guard readsWindowText else {
            return LiveCaretContext(charBeforeCaret: charBeforeCaretInFrontmostApp())
        }

        let windowTitle = focusedWindowTitle(pid: pid)
        let rawBefore = rawTextBeforeCaret(pid: pid, maxChars: maxChars)
        let charBefore = rawBefore?.last
        let cleanedBefore = rawBefore?
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return LiveCaretContext(
            windowTitle: windowTitle,
            textBeforeCaret: (cleanedBefore?.isEmpty == false) ? cleanedBefore : nil,
            charBeforeCaret: charBefore
        )
    }

    static func charBeforeCaretInFrontmostApp() -> Character? {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        let pid = frontApp.processIdentifier
        guard pid > 0, pid != getpid() else { return nil }
        return rawTextBeforeCaret(pid: pid, maxChars: 2)?.last
    }

    private static func focusedWindowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let windowRef,
              CFGetTypeID(windowRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let window = unsafeDowncast(windowRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, 0.15)
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return title
    }

    private static func rawTextBeforeCaret(pid: pid_t, maxChars: Int) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let focused = unsafeDowncast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focused, 0.15)

        // Never inspect password / secure text fields.
        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(focused, kAXSubroleAttribute as CFString, &subroleRef)
        if let subrole = subroleRef as? String, subrole == kAXSecureTextFieldSubrole {
            return nil
        }

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef,
              CFGetTypeID(rangeRef) == AXValueGetTypeID() else {
            return nil
        }
        let axRange = unsafeDowncast(rangeRef, to: AXValue.self)
        var selection = CFRange()
        guard AXValueGetValue(axRange, .cfRange, &selection), selection.location > 0 else {
            return nil
        }

        let length = min(maxChars, selection.location)
        var queryRange = CFRange(location: selection.location - length, length: length)
        guard let param = AXValueCreate(.cfRange, &queryRange) else { return nil }

        var textRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            focused,
            kAXStringForRangeParameterizedAttribute as CFString,
            param,
            &textRef
        ) == .success,
              let text = textRef as? String,
              !text.isEmpty else {
            return nil
        }
        return text
    }
}
