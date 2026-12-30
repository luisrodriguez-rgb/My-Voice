import Foundation
import AVFoundation
import CTinyASR

/// Full-context file transcriber using TinyASR's bounded sliding window (~2–3 MiB audio RAM even on hours-long files).
///
/// Includes a default 300 ms leading-silence pad (compensating timestamps automatically) to prevent
/// upstream Issue #107 on recordings that start abruptly mid-speech (common in WhatsApp voice notes).
public final class TinyASRFileTranscriber {
    public struct Options: Equatable, Sendable {
        /// Beam width (`4` = default high accuracy, `1` = greedy fastest).
        public var beam: UInt32
        /// Optional context biasing hints (proper nouns, domain glossary).
        public var context: TinyASRContext?
        /// Leading digital silence prepended before audio to guard against clipped opening words (Issue #107).
        /// Timestamps in emitted words are shifted back automatically.
        public var leadSilenceMs: Int
        /// Chunk size in samples pushed per iteration during one-shot transcription (default 5 s = 80,000 samples).
        public var chunkSamples: Int

        public init(
            beam: UInt32 = 4,
            context: TinyASRContext? = nil,
            leadSilenceMs: Int = 300,
            chunkSamples: Int = tinyASRSampleRate * 5
        ) {
            self.beam = beam
            self.context = context
            self.leadSilenceMs = max(0, leadSilenceMs)
            self.chunkSamples = max(tinyASRSampleRate / 2, chunkSamples)
        }
    }

    public struct Result: Equatable, Sendable {
        public let language: String
        public let words: [TinyASRWord]
        public let durationSeconds: Double

        public func formatted(as format: TinyASROutputFormat) -> String {
            TinyASRFormatter.format(words, as: format)
        }
    }

    private let model: TinyASRModel
    private let rawHandle: OpaquePointer
    private let leadSilenceSeconds: Double
    private var hasPushedLeadSilence = false
    private var isFinished = false

    public let language: String

    public init(model: TinyASRModel, language: String, options: Options = Options()) throws {
        var errBuf = [CChar](repeating: 0, count: 512)
        guard let handle = tinyasr_file_new(model.rawHandle, language, options.beam, &errBuf, errBuf.count) else {
            let reason = errBuf.withUnsafeBufferPointer { ptr in
                ptr.baseAddress.map { String(cString: $0) } ?? "unknown error"
            }
            throw TinyASRError.fileTranscriberCreationFailed(reason)
        }

        self.model = model
        self.rawHandle = handle
        self.leadSilenceSeconds = Double(options.leadSilenceMs) / 1000.0
        self.language = tinyasr_file_lang(handle).map { String(cString: $0) } ?? language

        if let ctx = options.context, !ctx.isEmpty {
            applyContext(ctx)
        }
    }

    public func applyContext(_ context: TinyASRContext?) {
        guard let ctx = context, !ctx.isEmpty else {
            tinyasr_file_set_context(rawHandle, nil, nil, nil, 0)
            return
        }
        tinyasr_file_set_context(rawHandle, ctx.title, ctx.description, ctx.caption, ctx.score)
    }

    /// Feeds 16 kHz mono Float32 samples and drains any ready decoded word pieces.
    public func push(_ samples: [Float]) -> [[TinyASRWord]] {
        push(samples[...])
    }

    /// Zero-copy slice overload for chunked streaming without extra allocations.
    public func push(_ samples: ArraySlice<Float>) -> [[TinyASRWord]] {
        guard !isFinished, !samples.isEmpty else { return [] }
        ensureLeadSilencePushed()
        samples.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                tinyasr_file_push(rawHandle, base, buf.count)
            }
        }
        return drainReadyPieces()
    }

    /// Signals end-of-audio and drains all remaining decoded word pieces.
    public func finish() -> [[TinyASRWord]] {
        guard !isFinished else { return [] }
        isFinished = true
        ensureLeadSilencePushed()
        tinyasr_file_finish(rawHandle)
        return drainReadyPieces()
    }

    public var progress: Float {
        tinyasr_file_progress(rawHandle)
    }

    public var decodedSeconds: Float {
        max(0, tinyasr_file_position(rawHandle) - Float(leadSilenceSeconds))
    }

    private func ensureLeadSilencePushed() {
        guard !hasPushedLeadSilence else { return }
        hasPushedLeadSilence = true
        let padSamples = Int((leadSilenceSeconds * Double(tinyASRSampleRate)).rounded())
        guard padSamples > 0 else { return }
        let zeros = [Float](repeating: 0, count: padSamples)
        zeros.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                tinyasr_file_push(rawHandle, base, buf.count)
            }
        }
    }

    private func drainReadyPieces() -> [[TinyASRWord]] {
        var pieces: [[TinyASRWord]] = []
        while let cstr = tinyasr_file_next(rawHandle) {
            let json = String(cString: cstr)
            let rawWords = TinyASRJSONParser.parseWords(json)
            if !rawWords.isEmpty {
                let adjusted = shiftTimestamps(rawWords)
                pieces.append(adjusted)
            }
        }
        return pieces
    }

    private func shiftTimestamps(_ words: [TinyASRWord]) -> [TinyASRWord] {
        guard leadSilenceSeconds > 0 else { return words }
        return words.map { w in
            let s = max(0, w.start - leadSilenceSeconds)
            let e = max(s, w.end - leadSilenceSeconds)
            return TinyASRWord(text: w.text, start: s, end: e, join: w.join)
        }
    }

    deinit {
        tinyasr_file_free(rawHandle)
    }

    // MARK: - High-Level Convenience APIs

    /// Transcribes a complete 16 kHz mono Float32 buffer in chunks.
    public static func transcribe(
        pcm16k samples: [Float],
        model: TinyASRModel,
        language: String,
        options: Options = Options(),
        isCancelled: () -> Bool = { false },
        onProgress: ((Float) -> Void)? = nil
    ) throws -> Result {
        let transcriber = try TinyASRFileTranscriber(model: model, language: language, options: options)
        var allWords: [TinyASRWord] = []
        let step = options.chunkSamples
        var offset = 0

        while offset < samples.count {
            if isCancelled() { break }
            let end = min(samples.count, offset + step)
            for piece in transcriber.push(samples[offset..<end]) {
                allWords.append(contentsOf: piece)
            }
            offset = end
            onProgress?(Float(offset) / Float(max(1, samples.count)))
        }

        if !isCancelled() {
            for piece in transcriber.finish() {
                allWords.append(contentsOf: piece)
            }
            onProgress?(1.0)
        }

        return Result(
            language: transcriber.language,
            words: allWords,
            durationSeconds: Double(samples.count) / Double(tinyASRSampleRate)
        )
    }

    /// Decodes an audio or video file (native CoreAudio formats or `.opus`/`.ogg`/video via optional `ffmpeg`)
    /// and transcribes it, optionally detecting the language first when `language == nil`.
    public static func transcribeFile(
        at url: URL,
        model: TinyASRModel,
        language: String? = nil,
        detector: TinyASRLanguageDetector? = nil,
        fallbackLanguage: String? = nil,
        ffmpegURL: URL? = nil,
        options: Options = Options(),
        isCancelled: () -> Bool = { false },
        onProgress: ((Float) -> Void)? = nil
    ) throws -> Result {
        let pcm = try TinyASRAudioDecoder.decodeToPCM16k(url: url, ffmpegURL: ffmpegURL)

        let chosenLang: String
        if let explicit = language, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chosenLang = explicit
        } else if let detector, let detected = detector.detect(pcm16k: pcm, candidates: model.languages) {
            chosenLang = detected.language
        } else if let fb = fallbackLanguage {
            chosenLang = fb
        } else if let first = model.languages.first {
            chosenLang = first
        } else {
            throw TinyASRError.invalidLanguage("No language specified and model exposes no languages")
        }

        return try transcribe(
            pcm16k: pcm,
            model: model,
            language: chosenLang,
            options: options,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
    }
}

/// Decodes audio files into 16 kHz mono Float32 PCM using CoreAudio (`AVAudioFile`) when possible,
/// falling back to `ffmpeg` for containers macOS doesn't read natively (such as WhatsApp `.opus` / `.ogg`).
public enum TinyASRAudioDecoder {
    private static let ffmpegPreferredExtensions: Set<String> = [
        "opus", "ogg", "oga", "webm", "mkv", "avi", "mpeg", "mpg"
    ]

    public static func decodeToPCM16k(url: URL, ffmpegURL: URL? = nil) throws -> [Float] {
        let ext = url.pathExtension.lowercased()
        if !ffmpegPreferredExtensions.contains(ext) {
            if let native = try? decodeWithAVAudioFile(url: url), !native.isEmpty {
                return native
            }
        }

        if let ffmpeg = ffmpegURL ?? resolveSystemFFmpeg() {
            return try decodeWithFFmpeg(url: url, ffmpegURL: ffmpeg)
        }

        // Last attempt with AVAudioFile even for unknown extensions
        if let native = try? decodeWithAVAudioFile(url: url), !native.isEmpty {
            return native
        }

        throw TinyASRError.audioDecodeFailed("Unsupported format '.\(ext)' without ffmpeg available")
    }

    public static func decodeWithAVAudioFile(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let srcFormat = file.processingFormat
        guard let dstFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(tinyASRSampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw TinyASRError.audioDecodeFailed("Unable to create 16 kHz mono AVAudioFormat")
        }

        guard let converter = AVAudioConverter(from: srcFormat, to: dstFormat) else {
            throw TinyASRError.audioDecodeFailed("Unable to create AVAudioConverter")
        }

        let inputCapacity: AVAudioFrameCount = 16_384
        let ratio = dstFormat.sampleRate / max(1.0, srcFormat.sampleRate)
        let outputCapacity = AVAudioFrameCount(max(4096, ceil(Double(inputCapacity) * ratio) + 1024))

        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: inputCapacity),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outputCapacity) else {
            throw TinyASRError.audioDecodeFailed("Unable to allocate AVAudioPCMBuffer")
        }

        var samples: [Float] = []
        let expectedFrames = Int(ceil(Double(file.length) * ratio))
        if expectedFrames > 0 { samples.reserveCapacity(expectedFrames) }

        final class ConverterState: @unchecked Sendable {
            let file: AVAudioFile
            let inBuffer: AVAudioPCMBuffer
            let inputCapacity: AVAudioFrameCount
            var reachedEOF = false

            init(file: AVAudioFile, inBuffer: AVAudioPCMBuffer, inputCapacity: AVAudioFrameCount) {
                self.file = file
                self.inBuffer = inBuffer
                self.inputCapacity = inputCapacity
            }
        }

        let convState = ConverterState(file: file, inBuffer: inBuffer, inputCapacity: inputCapacity)
        while true {
            outBuffer.frameLength = 0
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if convState.reachedEOF {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    convState.inBuffer.frameLength = 0
                    try convState.file.read(into: convState.inBuffer, frameCount: convState.inputCapacity)
                    if convState.inBuffer.frameLength == 0 {
                        convState.reachedEOF = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return convState.inBuffer
                } catch {
                    convState.reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }

            if let convError {
                throw TinyASRError.audioDecodeFailed(convError.localizedDescription)
            }

            if outBuffer.frameLength > 0, let channelData = outBuffer.floatChannelData?[0] {
                let count = Int(outBuffer.frameLength)
                samples.append(contentsOf: UnsafeBufferPointer(start: channelData, count: count))
            }

            if status == .endOfStream || status == .error {
                break
            }
        }

        return samples
    }

    public static func decodeWithFFmpeg(url: URL, ffmpegURL: URL) throws -> [Float] {
        let process = Process()
        process.executableURL = ffmpegURL
        process.arguments = [
            "-nostdin", "-hide_banner", "-nostats", "-loglevel", "error",
            "-i", url.path,
            "-vn", "-ar", "\(tinyASRSampleRate)", "-ac", "1",
            "-f", "f32le", "pipe:1"
        ]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw TinyASRError.audioDecodeFailed("Failed to launch ffmpeg: \(error.localizedDescription)")
        }

        // Drain stdout & stderr concurrently before waitUntilExit to avoid UNIX pipe deadlocks.
        final class PipeStore: @unchecked Sendable {
            private let lock = NSLock()
            private var out = Data()
            private var err = Data()

            func setOut(_ data: Data) { lock.withLock { out = data } }
            func setErr(_ data: Data) { lock.withLock { err = data } }
            func snapshot() -> (Data, Data) { lock.withLock { (out, err) } }
        }

        let store = PipeStore()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            store.setOut(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            store.setErr(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.wait()
        process.waitUntilExit()

        let (outData, errData) = store.snapshot()

        guard process.terminationStatus == 0 else {
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
            throw TinyASRError.audioDecodeFailed("ffmpeg failed: \(errMsg)")
        }

        let count = outData.count / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        return outData.withUnsafeBytes { rawBuf in
            Array(rawBuf.bindMemory(to: Float.self).prefix(count))
        }
    }

    private static func resolveSystemFFmpeg() -> URL? {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }
}
