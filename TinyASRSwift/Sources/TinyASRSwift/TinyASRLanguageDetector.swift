import Foundation
import CTinyASR
import CTinyASRBridge

/// Spoken-language detector powered by `tinylid` (4-bit Whisper-tiny encoder, ~4 MiB) + Silero VAD.
///
/// Use this before creating a `TinyASRSession` or `TinyASRFileTranscriber` whenever the spoken language
/// is not known ahead of time (TinyASR v10 requires exactly one language per recognition).
public final class TinyASRLanguageDetector: @unchecked Sendable {
    private let rawHandle: OpaquePointer
    public let supportedLanguages: [String]

    public init(modelURL: URL, vadURL: URL? = nil, threads: UInt32 = 0) throws {
        let modelData: Data
        do {
            modelData = try Data(contentsOf: modelURL)
        } catch {
            throw TinyASRError.languageDetectorLoadFailed(error.localizedDescription)
        }

        let handle: OpaquePointer? = modelData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return tinylid_load(base, rawBuf.count)
        }
        guard let validHandle = handle else {
            throw TinyASRError.languageDetectorLoadFailed("Invalid tinylid model file at \(modelURL.path)")
        }

        if let vadURL {
            do {
                let vadData = try Data(contentsOf: vadURL)
                let rc: Int32 = vadData.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                    return tinylid_set_vad(validHandle, base, rawBuf.count)
                }
                if rc != 0 {
                    tinylid_free(validHandle)
                    throw TinyASRError.languageDetectorLoadFailed("Invalid Silero VAD file at \(vadURL.path)")
                }
            } catch let e as TinyASRError {
                throw e
            } catch {
                tinylid_free(validHandle)
                throw TinyASRError.languageDetectorLoadFailed(error.localizedDescription)
            }
        }

        let effectiveThreads = (threads == 0) ? tinyasr_apple_perf_cores() : threads
        tinylid_enable_gcd(validHandle, effectiveThreads)

        let count = tinylid_num_languages(validHandle)
        var langs: [String] = []
        langs.reserveCapacity(Int(count))
        for i in 0..<count {
            if let cstr = tinylid_language(validHandle, i) {
                langs.append(String(cString: cstr))
            }
        }

        self.rawHandle = validHandle
        self.supportedLanguages = langs
    }

    public convenience init(pack: TinyASRModelPack, threads: UInt32 = 0) throws {
        guard let lidURL = pack.languageDetectorURL else {
            throw TinyASRError.missingModelFiles("tinylid.bin not found alongside ASR model")
        }
        try self.init(modelURL: lidURL, vadURL: pack.vadModelURL, threads: threads)
    }

    /// Detects the spoken language among `candidates` (pass empty array to consider all 78 languages).
    /// Returns `nil` when no speech is detected in the audio.
    public func detect(pcm16k samples: [Float], candidates: [String] = []) -> TinyASRLanguageDetection? {
        guard !samples.isEmpty else { return nil }
        let candidateList = candidates.joined(separator: ",")
        var langBuf = [CChar](repeating: 0, count: 32)
        var prob: Float = 0

        let rc: Int32 = samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return -1 }
            if candidateList.isEmpty {
                return tinylid_detect(rawHandle, base, buf.count, nil, &langBuf, langBuf.count, &prob)
            } else {
                return tinylid_detect(rawHandle, base, buf.count, candidateList, &langBuf, langBuf.count, &prob)
            }
        }

        guard rc == 1 else { return nil }
        let detected = langBuf.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { String(cString: $0) } ?? ""
        }
        guard !detected.isEmpty else { return nil }
        return TinyASRLanguageDetection(language: detected, probability: prob)
    }

    deinit {
        tinylid_free(rawHandle)
    }
}
