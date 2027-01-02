import Foundation
import TinyASRSwift

/// Transcribes an audio or video file from disk, entirely on this Mac.
///
/// It loads its own copy of the model and frees it at the end, so dictation keeps working meanwhile.
public enum FileTranscription {
    public enum Progress: Equatable, Sendable {
        /// Loading the model, decoding the audio and detecting the language.
        case preparing
        /// Fraction already transcribed, in `[0, 1]`.
        case transcribing(Double)
    }

    public enum Failure: LocalizedError, Equatable {
        case unreadable(fileName: String)
        case modelsMissing
        case engine(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let name):
                return "No se pudo leer el audio de «\(name)». Puede estar dañado o en un formato que macOS no abre; para WebM o MKV hace falta tener instalado ffmpeg."
            case .modelsMissing:
                return "Faltan los modelos de voz en este Mac."
            case .engine(let detail):
                return "No se pudo transcribir el archivo. Detalle: \(detail)"
            }
        }
    }

    /// Below this, a short or noisy clip is better served by the language chosen in Preferences.
    private static let minimumLanguageConfidence: Float = 0.5
    private static let queue = DispatchQueue(label: "com.myvoice.file-transcription", qos: .userInitiated)

    /// Detects the language and transcribes `url` with the personal dictionary applied.
    /// Cancelling the surrounding task stops the work and throws `CancellationError`.
    public static func transcribe(
        _ url: URL,
        settings: DictationSettings,
        modelStore: TinyASRModelStore = .shared,
        onProgress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) async throws -> TinyASRFileTranscriber.Result {
        let cancellation = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try run(url, settings: settings, modelStore: modelStore, cancellation: cancellation, onProgress: onProgress)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func run(
        _ url: URL,
        settings: DictationSettings,
        modelStore: TinyASRModelStore,
        cancellation: CancellationFlag,
        onProgress: @escaping (Progress) -> Void
    ) throws -> TinyASRFileTranscriber.Result {
        do {
            try cancellation.check()
            onProgress(.preparing)
            let pcm = try TinyASRAudioDecoder.decodeToPCM16k(url: url)
            try cancellation.check()
            let pack = try modelStore.resolvePack(named: settings.modelPackName)
            let model = try TinyASRModel(pack: pack)
            let language = detectLanguage(pcm, pack: pack, model: model) ?? settings.language
            try cancellation.check()

            onProgress(.transcribing(0))
            let result = try TinyASRFileTranscriber.transcribe(
                pcm16k: pcm,
                model: model,
                language: model.languages.contains(language) ? language : (model.languages.first ?? language),
                options: .init(beam: settings.beamWidth, context: settings.buildContext()),
                isCancelled: { cancellation.isCancelled },
                onProgress: { onProgress(.transcribing(Double($0))) }
            )
            try cancellation.check()
            return result
        } catch let error as TinyASRError {
            switch error {
            case .audioDecodeFailed: throw Failure.unreadable(fileName: url.lastPathComponent)
            case .missingModelFiles: throw Failure.modelsMissing
            default: throw Failure.engine(error.localizedDescription)
            }
        }
    }

    private static func detectLanguage(_ pcm: [Float], pack: TinyASRModelPack, model: TinyASRModel) -> String? {
        guard let detector = try? TinyASRLanguageDetector(pack: pack),
              let detected = detector.detect(pcm16k: pcm, candidates: model.languages),
              detected.probability >= minimumLanguageConfidence else {
            return nil
        }
        return detected.language
    }
}

private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
    func check() throws { if isCancelled { throw CancellationError() } }
}
