import Foundation

/// Describes a resolved set of uncompressed TinyASR model files on disk.
public struct TinyASRModelPack: Equatable, Sendable {
    public let asrModelURL: URL
    public let vadModelURL: URL
    public let paragraphModelURL: URL?
    public let languageDetectorURL: URL?

    public init(
        asrModelURL: URL,
        vadModelURL: URL,
        paragraphModelURL: URL? = nil,
        languageDetectorURL: URL? = nil
    ) {
        self.asrModelURL = asrModelURL
        self.vadModelURL = vadModelURL
        self.paragraphModelURL = paragraphModelURL
        self.languageDetectorURL = languageDetectorURL
    }
}

/// Manages a shared on-disk model directory so multiple macOS apps (e.g. MandaLemon + Global Dictation)
/// reuse the same ~35 MB `.tzf` model files without duplicating them across app bundles.
public struct TinyASRModelStore: Sendable {
    public let directory: URL

    /// Shared default location: `~/Library/Application Support/TinyASR/models`.
    public static var shared: TinyASRModelStore {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return TinyASRModelStore(directory: appSupport.appendingPathComponent("TinyASR/models", isDirectory: true))
    }

    public init(directory: URL) {
        self.directory = directory
    }

    /// Resolves a model pack by pack name (e.g. `"en-es-it-pt"` -> `en-es-it-pt.tzf`) inside `directory`.
    public func resolvePack(named packName: String = "en-es-it-pt") throws -> TinyASRModelPack {
        let fm = FileManager.default
        let fileName = packName.hasSuffix(".tzf") ? packName : "\(packName).tzf"
        let asrURL = directory.appendingPathComponent(fileName)
        let vadURL = directory.appendingPathComponent("silero_vad.onnx")
        let paraURL = directory.appendingPathComponent("tinypar.tpar")
        let lidURL = directory.appendingPathComponent("tinylid.bin")

        guard fm.fileExists(atPath: asrURL.path) else {
            throw TinyASRError.missingModelFiles("ASR model not found at \(asrURL.path)")
        }
        guard fm.fileExists(atPath: vadURL.path) else {
            throw TinyASRError.missingModelFiles("Silero VAD model not found at \(vadURL.path)")
        }

        return TinyASRModelPack(
            asrModelURL: asrURL,
            vadModelURL: vadURL,
            paragraphModelURL: fm.fileExists(atPath: paraURL.path) ? paraURL : nil,
            languageDetectorURL: fm.fileExists(atPath: lidURL.path) ? lidURL : nil
        )
    }

    /// Lists all uncompressed `.tzf` pack names present in `directory`.
    public func installedPackNames() -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return items
            .filter { $0.pathExtension == "tzf" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }
}
