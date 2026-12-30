import Foundation
import CTinyASR
import CTinyASRBridge

/// Live streaming speech-recognition session built for real-time microphone dictation (Rumbo 1).
///
/// Feed 16 kHz mono Float32 chunks as they arrive from `AVAudioEngine`, inspect `currentText`
/// or returned `TinyASREvent`s for instant HUD updates, and call `finish()` when the user releases
/// the push-to-talk hotkey.
public final class TinyASRSession {
    public struct Options: Equatable, Sendable {
        /// Beam width for full-context second-pass re-decodes (`4` = default, `1` = greedy fastest).
        public var beam: UInt32
        /// Enables low-CPU mode for slower devices (leave `false` on Apple Silicon).
        public var lowCPU: Bool
        /// Optional personal dictionary / domain hotwords applied to full-context re-decodes.
        public var context: TinyASRContext?

        public init(beam: UInt32 = 4, lowCPU: Bool = false, context: TinyASRContext? = nil) {
            self.beam = beam
            self.lowCPU = lowCPU
            self.context = context
        }
    }

    private let model: TinyASRModel
    private let rawHandle: OpaquePointer
    private var isFinished = false

    public let language: String
    public private(set) var pushedSamples: Int = 0
    public private(set) var committedWords: [TinyASRWord] = []
    public private(set) var partialOpenWords: [TinyASRWord] = []
    public private(set) var partialTailWords: [TinyASRWord] = []
    public private(set) var lastEndOfUtterance: (at: Double, probability: Double)?

    /// Total audio duration pushed to this session so far, in seconds.
    /// Useful to trigger a safe session rotation on ultra-long continuous dictations (guarding Issues #72/#127).
    public var elapsedAudioSeconds: Double {
        Double(pushedSamples) / Double(tinyASRSampleRate)
    }

    /// Combined live transcript (`committed + partialOpen + partialTail`) ready for HUD preview.
    public var currentText: String {
        TinyASRFormatter.joinWords(committedWords + partialOpenWords + partialTailWords)
    }

    /// Finalized transcript text so far (only committed words).
    public var committedText: String {
        TinyASRFormatter.joinWords(committedWords)
    }

    public init(model: TinyASRModel, language: String, options: Options = Options()) throws {
        var errBuf = [CChar](repeating: 0, count: 512)
        guard let handle = tinyasr_session_new_with_clock(
            model.rawHandle,
            language,
            options.beam,
            options.lowCPU ? 1 : 0,
            &errBuf,
            errBuf.count
        ) else {
            let reason = errBuf.withUnsafeBufferPointer { ptr in
                ptr.baseAddress.map { String(cString: $0) } ?? "unknown error"
            }
            throw TinyASRError.sessionCreationFailed(reason)
        }

        self.model = model
        self.rawHandle = handle
        self.language = tinyasr_session_lang(handle).map { String(cString: $0) } ?? language

        if let ctx = options.context, !ctx.isEmpty {
            updateContext(ctx)
        }
    }

    /// Updates or clears context biasing hotwords for subsequent full-context re-decodes.
    public func updateContext(_ context: TinyASRContext?) {
        guard let ctx = context, !ctx.isEmpty else {
            tinyasr_session_set_context(rawHandle, nil, nil, nil, 0)
            return
        }
        tinyasr_session_set_context(rawHandle, ctx.title, ctx.description, ctx.caption, ctx.score)
    }

    /// Pushes live 16 kHz mono Float32 microphone samples and updates internal live state.
    @discardableResult
    public func push(_ samples: [Float]) -> [TinyASREvent] {
        guard !isFinished, !samples.isEmpty else { return [] }
        pushedSamples += samples.count
        let cstr: UnsafePointer<CChar>? = samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return tinyasr_session_push(rawHandle, base, buf.count)
        }
        return ingest(cstr)
    }

    /// Freezes the open utterance and returns final commit/replace events.
    @discardableResult
    public func finish() -> [TinyASREvent] {
        guard !isFinished else { return [] }
        isFinished = true
        let cstr = tinyasr_session_finish(rawHandle)
        let events = ingest(cstr)
        partialOpenWords.removeAll()
        partialTailWords.removeAll()
        return events
    }

    private func ingest(_ cstr: UnsafePointer<CChar>?) -> [TinyASREvent] {
        guard let cstr else { return [] }
        let json = String(cString: cstr)
        let events = TinyASRJSONParser.parseEvents(json)
        for event in events {
            switch event {
            case .commit(let words):
                committedWords.append(contentsOf: words)
                partialOpenWords.removeAll()
                partialTailWords.removeAll()
            case .replace(let words):
                committedWords = words
                partialOpenWords.removeAll()
                partialTailWords.removeAll()
            case .partial(let open, let tail):
                partialOpenWords = open
                partialTailWords = tail
            case .endOfUtterance(let at, let p):
                lastEndOfUtterance = (at, p)
            }
        }
        return events
    }

    deinit {
        tinyasr_session_free(rawHandle)
    }
}
