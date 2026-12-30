import Foundation
import TinyASRSwift

/// Observable snapshot of live dictation state pushed to UI / HUD layers.
public struct DictationSnapshot: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case loadingModel
        case listening
        case finalizing
        case error(String)
    }

    public var phase: Phase
    public var liveText: String
    public var audioLevel: Float
    public var language: String
    public var elapsedSeconds: Double

    public init(
        phase: Phase = .idle,
        liveText: String = "",
        audioLevel: Float = 0,
        language: String = "es",
        elapsedSeconds: Double = 0
    ) {
        self.phase = phase
        self.liveText = liveText
        self.audioLevel = audioLevel
        self.language = language
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Core streaming dictation controller managing model lifecycle, live `TinyASRSession`,
/// personal dictionary Context Biasing, automatic long-session rotation (Issues #72/#127),
/// and optional idle RAM release.
public final class DictationCoordinator: @unchecked Sendable {
    public var onSnapshot: (@Sendable (DictationSnapshot) -> Void)?
    /// Fired when a forgotten recording hits the hard safety limit (default 10 minutes).
    public var onSafetyLimitReached: (@Sendable () -> Void)?

    private let modelStore: TinyASRModelStore
    private let settingsStore: DictationSettingsStore
    private let workQueue = DispatchQueue(label: "com.myvoice.asr.worker", qos: .userInitiated)
    private let maxTotalRecordingSeconds: Double = 600

    private var loadedModel: TinyASRModel?
    private var loadedPackName: String?
    private var activeSession: TinyASRSession?
    private var rotatedSegments: [String] = []
    private var activeSettings: DictationSettings
    private var activeLiveContext: LiveCaretContext?
    private var idleTimer: DispatchWorkItem?
    private var totalElapsedSeconds: Double = 0
    private var isListening = false
    private var lastEmittedText: String = ""
    private var lastEmitUptime: TimeInterval = 0
    private var safetyStopFired = false

    public init(
        modelStore: TinyASRModelStore = .shared,
        settingsStore: DictationSettingsStore = DictationSettingsStore()
    ) {
        self.modelStore = modelStore
        self.settingsStore = settingsStore
        self.activeSettings = settingsStore.current
    }

    /// Preloads the configured model in the background so the very first hotkey press is instant.
    public func preloadModel(completion: (@Sendable (Result<Void, Error>) -> Void)? = nil) {
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                _ = try self.ensureModelLoaded(for: self.settingsStore.current)
                completion?(.success(()))
            } catch {
                completion?(.failure(error))
            }
        }
    }

    /// Starts a live recognition session (loading the model if needed).
    public func beginSession(
        liveContext: LiveCaretContext? = nil,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.cancelIdleUnload()
            let settings = self.settingsStore.current
            self.activeSettings = settings
            self.activeLiveContext = liveContext

            do {
                if self.loadedModel == nil || self.loadedPackName != settings.modelPackName {
                    self.emit(DictationSnapshot(phase: .loadingModel, language: settings.language))
                }
                let model = try self.ensureModelLoaded(for: settings)
                let session = try self.makeSession(model: model, settings: settings, liveContext: liveContext)
                self.activeSession = session
                self.rotatedSegments.removeAll(keepingCapacity: true)
                self.totalElapsedSeconds = 0
                self.lastEmittedText = ""
                self.lastEmitUptime = 0
                self.safetyStopFired = false
                self.isListening = true
                self.emit(DictationSnapshot(phase: .listening, liveText: "", audioLevel: 0, language: session.language, elapsedSeconds: 0))
                completion(.success(()))
            } catch {
                self.isListening = false
                self.emit(DictationSnapshot(phase: .error(error.localizedDescription), language: settings.language))
                completion(.failure(error))
            }
        }
    }

    /// Feeds live 16 kHz mono Float32 samples into the active streaming session.
    public func feedAudio(_ samples16k: [Float], level: Float) {
        workQueue.async { [weak self] in
            guard let self, self.isListening, let session = self.activeSession else { return }
            let events = session.push(samples16k)
            let chunkSec = Double(samples16k.count) / Double(tinyASRSampleRate)
            self.totalElapsedSeconds += chunkSec

            // Pause-aware safety rotation (Issues #72/#127):
            // Once past `softLimit` (maxSessionSeconds - 15s), wait for a natural sentence boundary
            // (EOU > 0.5 or clean commit with empty partials) so we never chop mid-sentence with "...".
            // Only force-rotate at `hardLimit` (maxSessionSeconds + 35s) if there was no pause at all.
            if self.activeSettings.maxSessionSeconds > 0, let model = self.loadedModel {
                let softLimit = max(30, self.activeSettings.maxSessionSeconds - 15)
                let hardLimit = self.activeSettings.maxSessionSeconds + 35
                let atNaturalBoundary = events.contains { event in
                    switch event {
                    case .endOfUtterance(_, let p): return p > 0.5
                    case .commit: return session.partialOpenWords.isEmpty && session.partialTailWords.isEmpty
                    default: return false
                    }
                }
                let shouldRotate = (session.elapsedAudioSeconds >= softLimit && atNaturalBoundary)
                    || session.elapsedAudioSeconds >= hardLimit

                if shouldRotate {
                    _ = session.finish()
                    let segment = session.committedText
                    if !segment.isEmpty {
                        self.rotatedSegments.append(segment)
                    }
                    if let next = try? self.makeSession(model: model, settings: self.activeSettings, liveContext: self.activeLiveContext) {
                        self.activeSession = next
                    }
                }
            }

            let combined = self.combinedLiveText()
            let now = ProcessInfo.processInfo.systemUptime
            if combined != self.lastEmittedText || (now - self.lastEmitUptime) >= 0.055 {
                self.lastEmittedText = combined
                self.lastEmitUptime = now
                self.emit(DictationSnapshot(
                    phase: .listening,
                    liveText: combined,
                    audioLevel: level,
                    language: self.activeSession?.language ?? self.activeSettings.language,
                    elapsedSeconds: self.totalElapsedSeconds
                ))
            }

            if self.totalElapsedSeconds >= self.maxTotalRecordingSeconds && !self.safetyStopFired {
                self.safetyStopFired = true
                self.onSafetyLimitReached?()
            }
        }
    }

    /// Finishes the active session and returns the final transcript string.
    public func finishSession(completion: @escaping @Sendable (String) -> Void) {
        workQueue.async { [weak self] in
            guard let self else {
                completion("")
                return
            }
            guard self.isListening, let session = self.activeSession else {
                completion("")
                return
            }
            self.isListening = false
            self.emit(DictationSnapshot(
                phase: .finalizing,
                liveText: self.combinedLiveText(),
                audioLevel: 0,
                language: session.language,
                elapsedSeconds: self.totalElapsedSeconds
            ))

            _ = session.finish()
            let lastSegment = session.committedText
            if !lastSegment.isEmpty {
                self.rotatedSegments.append(lastSegment)
            }
            let rawFinal = self.rotatedSegments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let finalText = (self.activeSettings.appendTrailingSpace && !rawFinal.isEmpty) ? (rawFinal + " ") : rawFinal

            self.activeSession = nil
            self.rotatedSegments.removeAll(keepingCapacity: true)
            self.emit(DictationSnapshot(phase: .idle, liveText: "", audioLevel: 0, language: self.activeSettings.language, elapsedSeconds: 0))
            self.scheduleIdleUnload()
            completion(finalText)
        }
    }

    /// Aborts the current session without emitting text.
    public func cancelSession() {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.isListening = false
            self.activeSession = nil
            self.rotatedSegments.removeAll(keepingCapacity: true)
            self.emit(DictationSnapshot(phase: .idle, liveText: "", audioLevel: 0, language: self.activeSettings.language, elapsedSeconds: 0))
            self.scheduleIdleUnload()
        }
    }

    /// Immediately frees the loaded ASR model from RAM (it reloads automatically on the next session).
    public func unloadModel() {
        workQueue.async { [weak self] in
            guard let self, !self.isListening else { return }
            self.loadedModel = nil
            self.loadedPackName = nil
        }
    }

    // MARK: - Helpers

    private func ensureModelLoaded(for settings: DictationSettings) throws -> TinyASRModel {
        if let existing = loadedModel, loadedPackName == settings.modelPackName {
            return existing
        }
        let pack = try modelStore.resolvePack(named: settings.modelPackName)
        let model = try TinyASRModel(pack: pack)
        self.loadedModel = model
        self.loadedPackName = settings.modelPackName
        return model
    }

    private func makeSession(
        model: TinyASRModel,
        settings: DictationSettings,
        liveContext: LiveCaretContext?
    ) throws -> TinyASRSession {
        let lang = model.languages.contains(settings.language) ? settings.language : (model.languages.first ?? settings.language)
        return try TinyASRSession(
            model: model,
            language: lang,
            options: TinyASRSession.Options(
                beam: settings.beamWidth,
                lowCPU: false,
                context: settings.buildContext(live: liveContext)
            )
        )
    }

    private func combinedLiveText() -> String {
        var parts = rotatedSegments
        if let current = activeSession?.currentText, !current.isEmpty {
            parts.append(current)
        }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func emit(_ snapshot: DictationSnapshot) {
        onSnapshot?(snapshot)
    }

    private func cancelIdleUnload() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func scheduleIdleUnload() {
        cancelIdleUnload()
        let timeout = activeSettings.idleUnloadSeconds
        guard timeout > 0 else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isListening else { return }
            self.loadedModel = nil
            self.loadedPackName = nil
        }
        idleTimer = item
        workQueue.asyncAfter(deadline: .now() + timeout, execute: item)
    }
}
