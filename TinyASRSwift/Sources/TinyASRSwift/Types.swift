import Foundation

/// Sample rate required by all TinyASR recognition and language-ID calls (16 kHz mono Float32 in [-1, 1]).
public let tinyASRSampleRate: Int = 16_000

/// A single recognized word (or paragraph break marker `"\n"` / `"\n\n"`) with timestamps in seconds.
public struct TinyASRWord: Equatable, Hashable, Sendable, Codable {
    public let text: String
    public let start: Double
    public let end: Double
    /// When `true`, this token attaches directly to the previous word without inserting a leading space
    /// (used for punctuation and paragraph breaks emitted by `tinypar`).
    public let join: Bool

    public init(text: String, start: Double, end: Double, join: Bool = false) {
        self.text = text
        self.start = start
        self.end = end
        self.join = join
    }

    private enum CodingKeys: String, CodingKey {
        case text, start, end, join
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try c.decode(String.self, forKey: .text)
        self.start = try c.decode(Double.self, forKey: .start)
        self.end = try c.decode(Double.self, forKey: .end)
        self.join = try c.decodeIfPresent(Bool.self, forKey: .join) ?? false
    }
}

/// Events emitted by a live streaming `TinyASRSession`.
public enum TinyASREvent: Equatable, Sendable {
    /// Finalized words appended to the transcript.
    case commit([TinyASRWord])
    /// Full-session replacement emitted at `finish()` when `tinypar` is loaded (adds paragraphs).
    case replace([TinyASRWord])
    /// Live provisional words not yet frozen: `open` (second-pass refined) + `tail` (streaming).
    case partial(open: [TinyASRWord], tail: [TinyASRWord])
    /// End-of-utterance detection at a pause (`probability > 0.5` ends the sentence).
    case endOfUtterance(at: Double, probability: Double)
}

/// Context biasing hints (hotwords / domain vocabulary / proper nouns) for beam-search decoding.
public struct TinyASRContext: Equatable, Sendable {
    /// Highest-priority text (e.g. personal dictionary phrases, window/chat title).
    public var title: String?
    /// Medium-priority text (e.g. project glossary, contact description).
    public var description: String?
    /// Lower-priority text (e.g. media caption or surrounding context).
    public var caption: String?
    /// Log-probability bonus per BPE token (`<= 0` uses the library default ~1.3–1.5).
    public var score: Float

    public init(title: String? = nil, description: String? = nil, caption: String? = nil, score: Float = 0) {
        self.title = title
        self.description = description
        self.caption = caption
        self.score = score
    }

    /// Convenience initializer for a list of hotwords or proper nouns (e.g. `["MandaLemon", "TinyASR", "Bun"]`).
    public init(phrases: [String], score: Float = 0) {
        let cleaned = phrases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.title = cleaned.isEmpty ? nil : cleaned.joined(separator: ", ")
        self.description = nil
        self.caption = nil
        self.score = score
    }

    public var isEmpty: Bool {
        let all = [title, description, caption]
        return all.allSatisfy { ($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ?? true }
    }
}

/// Result of automatic spoken-language detection via `tinylid`.
public struct TinyASRLanguageDetection: Equatable, Sendable {
    public let language: String
    public let probability: Float

    public init(language: String, probability: Float) {
        self.language = language
        self.probability = probability
    }
}

/// Output formats supported by `TinyASRFormatter` (aligned with MandaLemon output modes).
public enum TinyASROutputFormat: String, CaseIterable, Equatable, Sendable {
    case plainText
    case timestamps
    case srt

    public var fileExtension: String {
        self == .srt ? "srt" : "txt"
    }
}

/// Errors thrown by `TinyASRSwift`.
public enum TinyASRError: Error, LocalizedError, Equatable, Sendable {
    case modelLoadFailed(String)
    case paragraphModelLoadFailed(String)
    case languageDetectorLoadFailed(String)
    case invalidLanguage(String)
    case sessionCreationFailed(String)
    case fileTranscriberCreationFailed(String)
    case audioDecodeFailed(String)
    case missingModelFiles(String)

    public var errorDescription: String? {
        switch self {
        case .modelLoadFailed(let msg): return "Failed to load TinyASR model: \(msg)"
        case .paragraphModelLoadFailed(let msg): return "Failed to load paragraph model: \(msg)"
        case .languageDetectorLoadFailed(let msg): return "Failed to load language detector: \(msg)"
        case .invalidLanguage(let msg): return "Invalid TinyASR language: \(msg)"
        case .sessionCreationFailed(let msg): return "Failed to start live session: \(msg)"
        case .fileTranscriberCreationFailed(let msg): return "Failed to start file transcription: \(msg)"
        case .audioDecodeFailed(let msg): return "Failed to decode audio to 16 kHz mono PCM: \(msg)"
        case .missingModelFiles(let msg): return "Missing TinyASR model files: \(msg)"
        }
    }
}

/// Formatting utilities turning word arrays into clean text, timestamped lines, or SRT subtitles.
public enum TinyASRFormatter {
    public struct Cue: Equatable, Sendable {
        public let start: Double
        public let end: Double
        public let text: String

        public init(start: Double, end: Double, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }
    }

    /// Joins words honoring `join` flags (punctuation and `tinypar` paragraph markers).
    public static func joinWords(_ words: [TinyASRWord]) -> String {
        var result = ""
        for word in words {
            if word.text.isEmpty { continue }
            let firstScalar = word.text.unicodeScalars.first
            let startsNewSentenceToken = firstScalar.map {
                CharacterSet.alphanumerics.contains($0) || $0 == "¡" || $0 == "¿"
            } ?? false
            let endsWithSentencePunct = result.last.map { ".?!;:…。？！".contains($0) } ?? false

            if result.isEmpty || result.hasSuffix("\n") {
                result += word.text
            } else if word.join && !(startsNewSentenceToken && endsWithSentencePunct) {
                result += word.text
            } else {
                result += " " + word.text
            }
        }
        return fixGluedSentenceBoundaries(result.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Inserts a missing space in rare decoder-glued boundaries like `"Reindo...Otra"` or `"situación.Buscará"`,
    /// while preserving decimals (`3.5`), domains/filenames (`main.swift`), and acronyms (`U.S.A.`).
    static func fixGluedSentenceBoundaries(_ text: String) -> String {
        guard text.count >= 3 else { return text }
        let chars = Array(text)
        var out = String()
        out.reserveCapacity(text.count + 8)

        for i in 0..<chars.count {
            let c = chars[i]
            out.append(c)

            guard i + 1 < chars.count else { continue }
            let next = chars[i + 1]
            let isBoundaryPunct = (c == "." || c == "?" || c == "!" || c == "…")
            guard isBoundaryPunct else { continue }

            let nextStartsSentence = next.isUppercase || next == "¡" || next == "¿"
            guard nextStartsSentence else { continue }

            // Preserve acronyms like "U.S.A." or "S.A." (single uppercase letter immediately before a single '.').
            if c == ".", i >= 1, chars[i - 1].isUppercase {
                let prevIsDotOrStart = (i == 1) || (chars[i - 2] == ".") || (chars[i - 2] == " ")
                if prevIsDotOrStart { continue }
            }

            out.append(" ")
        }
        return out
    }

    /// Groups timed words into readable subtitle / timestamped cues.
    public static func buildCues(
        from words: [TinyASRWord],
        maxChars: Int = 84,
        maxDuration: Double = 5.5,
        pauseSplitSeconds: Double = 1.1
    ) -> [Cue] {
        var cues: [Cue] = []
        var bucket: [TinyASRWord] = []
        var bucketChars = 0

        func flush() {
            let text = joinWords(bucket)
            if !text.isEmpty, let first = bucket.first, let last = bucket.last {
                let start = max(0, first.start)
                let end = max(start + 0.15, last.end)
                cues.append(Cue(start: start, end: end, text: text))
            }
            bucket.removeAll(keepingCapacity: true)
            bucketChars = 0
        }

        for word in words {
            if word.text == "\n" || word.text == "\n\n" {
                flush()
                continue
            }

            if let prev = bucket.last, let first = bucket.first {
                let gap = word.start - prev.end
                let projectedDuration = word.end - first.start
                let projectedChars = bucketChars + (word.join ? 0 : 1) + word.text.count
                let endsSentence = prev.text.hasSuffix(".") || prev.text.hasSuffix("?") || prev.text.hasSuffix("!")
                    || prev.text.hasSuffix("。") || prev.text.hasSuffix("？") || prev.text.hasSuffix("！")

                if gap >= pauseSplitSeconds
                    || projectedDuration > maxDuration
                    || projectedChars > maxChars
                    || (endsSentence && bucketChars >= maxChars / 2)
                {
                    flush()
                }
            }

            bucket.append(word)
            bucketChars += (word.join ? 0 : 1) + word.text.count
        }
        flush()
        return cues
    }

    public static func format(_ words: [TinyASRWord], as format: TinyASROutputFormat) -> String {
        switch format {
        case .plainText:
            return joinWords(words)
        case .timestamps:
            let cues = buildCues(from: words, maxChars: 120, maxDuration: 10.0)
            let useHours = cues.contains { $0.start >= 3600 }
            return cues.map { cue in
                let total = max(0, Int(cue.start))
                let h = total / 3600
                let m = (total % 3600) / 60
                let s = total % 60
                let stamp = useHours
                    ? String(format: "[%02d:%02d:%02d]", h, m, s)
                    : String(format: "[%02d:%02d]", m, s)
                return "\(stamp) \(cue.text)"
            }.joined(separator: "\n")
        case .srt:
            let cues = buildCues(from: words)
            return cues.enumerated().map { idx, cue in
                "\(idx + 1)\n\(srtTimestamp(cue.start)) --> \(srtTimestamp(cue.end))\n\(cue.text)"
            }.joined(separator: "\n\n")
        }
    }

    private static func srtTimestamp(_ seconds: Double) -> String {
        let totalMs = max(0, Int((seconds * 1000.0).rounded()))
        let h = totalMs / 3_600_000
        let m = (totalMs % 3_600_000) / 60_000
        let s = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }
}

// MARK: - Internal JSON Decoding

struct RawTinyASREvent: Decodable {
    let type: String
    let words: [TinyASRWord]?
    let open: [TinyASRWord]?
    let tail: [TinyASRWord]?
    let at: Double?
    let p: Double?
}

enum TinyASRJSONParser {
    static func parseWords(_ json: String) -> [TinyASRWord] {
        guard let data = json.data(using: .utf8),
              let words = try? JSONDecoder().decode([TinyASRWord].self, from: data) else {
            return []
        }
        return words
    }

    static func parseEvents(_ json: String) -> [TinyASREvent] {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([RawTinyASREvent].self, from: data) else {
            return []
        }
        return raw.compactMap { item in
            switch item.type {
            case "commit":
                return .commit(item.words ?? [])
            case "replace":
                return .replace(item.words ?? [])
            case "partial":
                return .partial(open: item.open ?? [], tail: item.tail ?? [])
            case "eou":
                return .endOfUtterance(at: item.at ?? 0, probability: item.p ?? 0)
            default:
                return nil
            }
        }
    }
}
