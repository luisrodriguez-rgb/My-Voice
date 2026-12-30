import Foundation
import CTinyASR
import CTinyASRBridge

/// Thread-safe, immutable handle to loaded TinyASR models (`.tzf` + Silero VAD + optional `tinypar`).
///
/// A single `TinyASRModel` instance can safely serve multiple concurrent `TinyASRSession` or
/// `TinyASRFileTranscriber` instances across threads.
public final class TinyASRModel: @unchecked Sendable {
    let rawHandle: OpaquePointer
    public let languages: [String]
    public let chunkMilliseconds: UInt32
    public let hasParagraphModel: Bool
    public let threadCount: UInt32

    /// Version of the underlying TinyASR C library/format (currently 10).
    public static var libraryVersion: UInt32 {
        tinyasr_version()
    }

    /// Number of Apple Silicon performance cores detected on this Mac.
    public static var applePerformanceCores: UInt32 {
        tinyasr_apple_perf_cores()
    }

    /// Loads models directly from disk paths (streams `.tzf` tensors without duplicating the raw buffer in RAM).
    /// - Parameters:
    ///   - pack: Disk URLs for the `.tzf`, `silero_vad.onnx`, and optional `tinypar.tpar`.
    ///   - threads: Number of Apple GCD worker threads (`0` = automatic performance cores).
    public init(pack: TinyASRModelPack, threads: UInt32 = 0) throws {
        var errBuf = [CChar](repeating: 0, count: 512)
        guard let handle = tinyasr_load_file(pack.asrModelURL.path, pack.vadModelURL.path, &errBuf, errBuf.count) else {
            let reason = errBuf.withUnsafeBufferPointer { ptr in
                ptr.baseAddress.map { String(cString: $0) } ?? "unknown error"
            }
            throw TinyASRError.modelLoadFailed(reason)
        }

        var paraLoaded = false
        if let paraURL = pack.paragraphModelURL {
            var paraErr = [CChar](repeating: 0, count: 512)
            let ok = tinyasr_set_para_file(handle, paraURL.path, &paraErr, paraErr.count)
            if ok != 1 {
                tinyasr_free(handle)
                let reason = paraErr.withUnsafeBufferPointer { ptr in
                    ptr.baseAddress.map { String(cString: $0) } ?? "unknown error"
                }
                throw TinyASRError.paragraphModelLoadFailed(reason)
            }
            paraLoaded = true
        }

        let effectiveThreads = (threads == 0) ? tinyasr_apple_perf_cores() : threads
        tinyasr_enable_gcd(handle, effectiveThreads)

        let count = tinyasr_lang_count(handle)
        var langs: [String] = []
        langs.reserveCapacity(Int(count))
        for i in 0..<count {
            if let cstr = tinyasr_lang(handle, i) {
                langs.append(String(cString: cstr))
            }
        }

        self.rawHandle = handle
        self.languages = langs
        self.chunkMilliseconds = tinyasr_chunk_ms(handle)
        self.hasParagraphModel = paraLoaded
        self.threadCount = effectiveThreads
    }

    /// Convenience initializer resolving a pack from a `TinyASRModelStore`.
    public convenience init(
        packName: String = "en-es-it-pt",
        store: TinyASRModelStore = .shared,
        threads: UInt32 = 0
    ) throws {
        let pack = try store.resolvePack(named: packName)
        try self.init(pack: pack, threads: threads)
    }

    deinit {
        tinyasr_free(rawHandle)
    }
}
