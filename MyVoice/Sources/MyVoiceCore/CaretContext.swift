import Foundation
import TinyASRSwift

/// Snapshot of contextual information read safely from the frontmost macOS application
/// (never reads password / secure text fields).
public struct LiveCaretContext: Equatable, Sendable {
    public let windowTitle: String?
    public let textBeforeCaret: String?
    public let charBeforeCaret: Character?

    public init(windowTitle: String? = nil, textBeforeCaret: String? = nil, charBeforeCaret: Character? = nil) {
        self.windowTitle = windowTitle
        self.textBeforeCaret = textBeforeCaret
        self.charBeforeCaret = charBeforeCaret
    }
}

/// Pure, testable logic for combining personal dictionary + live window/caret context
/// and inserting smart leading spaces before pasting at the cursor.
public enum CaretSpacingLogic {
    private static let openingChars: Set<Character> = ["(", "[", "{", "\"", "'", "“", "‘", "¡", "¿", "/", "-", "—", "–"]
    private static let closingChars: Set<Character> = [",", ".", "?", "!", ";", ":", ")", "]", "}", "”", "’"]

    /// Returns `true` when pasting `nextText` right after `charBeforeCaret` needs a leading space
    /// (for example `"TRANSCRIBE"` + `"Esto es"` -> `" Esto es"`).
    public static func needsLeadingSpace(charBeforeCaret: Character?, nextText: String) -> Bool {
        guard let prev = charBeforeCaret, let first = nextText.first else { return false }
        if prev.isWhitespace || prev.isNewline || first.isWhitespace || first.isNewline {
            return false
        }
        if openingChars.contains(prev) || closingChars.contains(first) {
            return false
        }
        return true
    }

    /// Applies smart leading space if needed before inserting into a text field.
    public static func applyLeadingSpace(to text: String, charBeforeCaret: Character?) -> String {
        guard needsLeadingSpace(charBeforeCaret: charBeforeCaret, nextText: text) else { return text }
        return " " + text
    }

    /// Merges the user's personal dictionary (highest priority) with live window title and text before caret.
    public static func buildMergedContext(
        dictionary: [String],
        windowTitle: String?,
        textBeforeCaret: String?,
        score: Float = 0
    ) -> TinyASRContext? {
        let dictClean = dictionary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let titleText = dictClean.isEmpty ? nil : dictClean.joined(separator: ", ")

        let winClean = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let winText = (winClean?.isEmpty == false) ? winClean : nil

        let caretClean = textBeforeCaret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let caretText = (caretClean?.isEmpty == false) ? caretClean : nil

        // If dictionary is empty, promote window title into highest-priority slot.
        let ctx: TinyASRContext
        if let titleText {
            ctx = TinyASRContext(title: titleText, description: winText, caption: caretText, score: score)
        } else {
            ctx = TinyASRContext(title: winText, description: caretText, caption: nil, score: score)
        }
        return ctx.isEmpty ? nil : ctx
    }
}
