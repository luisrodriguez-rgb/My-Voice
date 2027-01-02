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
    /// Becomes `true` if > 3.2 seconds elapse with zero audible input (muted or wrong microphone).
    public var isMicrophoneSilent: Bool

    public init(
        phase: Phase = .idle,
        liveText: String = "",
        audioLevel: Float = 0,
        language: String = "es",
        elapsedSeconds: Double = 0,
        isMicrophoneSilent: Bool = false
    ) {
        self.phase = phase
        self.liveText = liveText
        self.audioLevel = audioLevel
        self.language = language
        self.elapsedSeconds = elapsedSeconds
        self.isMicrophoneSilent = isMicrophoneSilent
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
    private let pendingLock = NSLock()
    // Guarded by `pendingLock`:
    private struct PendingAudio {
        var samples: [Float] = []
        var peakLevel: Float = 0

        mutating func append(_ newSamples: [Float], level: Float) {
            samples.append(contentsOf: newSamples)
            peakLevel = max(peakLevel, level)
        }
    }
    /// Audio waiting to be recognized, keyed by session. A session without an entry no longer accepts audio.
    private var pendingAudio: [UInt64: PendingAudio] = [:]
    private var newestSessionID: UInt64 = 0
    private var drainScheduled = false
    private var lastAudioUptime: TimeInterval = 0

    private let maxTotalRecordingSeconds: Double = 600

    private var loadedModel: TinyASRModel?
    private var loadedPackName: String?
    private var activeSession: TinyASRSession?
    private var activeSessionID: UInt64 = 0
    private var rotatedSegments: [String] = []
    private var activeSettings: DictationSettings
    private var activeLiveContext: LiveCaretContext?
    private var idleTimer: DispatchWorkItem?
    private var totalElapsedSeconds: Double = 0
    private var hasDetectedAudioSignal = false
    private var lastEmittedSilenceFlag = false
    private var isListening = false
    private var lastEmittedText: String = ""
    private var lastEmitUptime: TimeInterval = 0
    private var safetyStopFired = false
    private var listeningSinceUptime: TimeInterval = 0
    private var watchdog: DispatchSourceTimer?
    private let silentWarningThresholdSeconds: Double = 3.2
    /// The microphone delivers a buffer every ~0.1 s at most, so a gap this long means it is gone.
    private let stalledAudioThresholdSeconds: Double = 2.0
    private let audibleLevelThreshold: Float = 0.025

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
                let settings = self.settingsStore.current
                _ = try self.ensureModelLoaded(for: settings)
                if !self.isListening {
                    self.scheduleIdleUnload(after: settings.idleUnloadSeconds)
                }
                completion?(.success(()))
            } catch {
                completion?(.failure(error))
            }
        }
    }

    /// Starts a live recognition session (loading the model if needed).
    ///
    /// Audio can be fed as soon as this returns: it is kept until the model is ready, so the first words
    /// are not lost while it loads.
    public func beginSession(
        liveContext: LiveCaretContext? = nil,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        let sessionID: UInt64 = pendingLock.withLock {
            newestSessionID &+= 1
            pendingAudio[newestSessionID] = PendingAudio()
            lastAudioUptime = ProcessInfo.processInfo.systemUptime
            return newestSessionID
        }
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
                self.activeSessionID = sessionID
                self.rotatedSegments.removeAll(keepingCapacity: true)
                self.totalElapsedSeconds = 0
                self.hasDetectedAudioSignal = false
                self.lastEmittedSilenceFlag = false
                self.lastEmittedText = ""
                self.lastEmitUptime = 0
                self.safetyStopFired = false
                self.isListening = true
                self.startWatchdog()
                self.emit(DictationSnapshot(phase: .listening, liveText: "", audioLevel: 0, language: session.language, elapsedSeconds: 0, isMicrophoneSilent: false))
                completion(.success(()))
                self.drainPendingAudio()
            } catch {
                self.isListening = false
                self.stopWatchdog()
                self.discardPendingAudio(for: sessionID)
                self.emit(DictationSnapshot(phase: .error(error.localizedDescription), language: settings.language))
                completion(.failure(error))
            }
        }
    }

    /// Feeds live 16 kHz mono Float32 samples into the active streaming session.
    /// Coalesces rapid audio chunks into a single contiguous batch when ASR rescoring is busy
    /// so `workQueue` never accumulates stale backlogs or stutters.
    public func feedAudio(_ samples16k: [Float], level: Float) {
        guard !samples16k.isEmpty else { return }
        let shouldSchedule: Bool = pendingLock.withLock {
            guard pendingAudio[newestSessionID]?.append(samples16k, level: level) != nil else { return false }
            lastAudioUptime = ProcessInfo.processInfo.systemUptime
            if drainScheduled {
                return false
            }
            drainScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        workQueue.async { [weak self] in
            self?.drainPendingAudio()
        }
    }

    private func drainPendingAudio() {
        while true {
            let batch: PendingAudio? = pendingLock.withLock {
                guard isListening, let pending = pendingAudio[activeSessionID], !pending.samples.isEmpty else {
                    drainScheduled = false
                    return nil
                }
                pendingAudio[activeSessionID] = PendingAudio()
                return pending
            }
            guard let batch, let session = activeSession else { return }
            processAudioBatch(batch.samples, level: batch.peakLevel, session: session)
        }
    }

    private func discardPendingAudio(for sessionID: UInt64) {
        pendingLock.withLock { pendingAudio[sessionID] = nil }
    }

    private func processAudioBatch(_ samples16k: [Float], level: Float, session: TinyASRSession) {
        let events = session.push(samples16k)
        let chunkSec = Double(samples16k.count) / Double(tinyASRSampleRate)
        totalElapsedSeconds += chunkSec

        // Pause-aware safety rotation (Issues #72/#127):
        // Once past `softLimit` (maxSessionSeconds - 15s), wait for a natural sentence boundary
        // (EOU > 0.5 or clean commit with empty partials) so we never chop mid-sentence with "...".
        // Only force-rotate at `hardLimit` (maxSessionSeconds + 35s) if there was no pause at all.
        if activeSettings.maxSessionSeconds > 0, let model = loadedModel {
            let softLimit = max(30, activeSettings.maxSessionSeconds - 15)
            let hardLimit = activeSettings.maxSessionSeconds + 35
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
                    rotatedSegments.append(segment)
                }
                if let next = try? makeSession(model: model, settings: activeSettings, liveContext: activeLiveContext) {
                    activeSession = next
                }
            }
        }

        let combined = combinedLiveText()
        if level >= audibleLevelThreshold || !combined.isEmpty {
            hasDetectedAudioSignal = true
        }
        let now = ProcessInfo.processInfo.systemUptime
        let micAppearsSilent = microphoneAppearsSilent(at: now)

        if combined != lastEmittedText || micAppearsSilent != lastEmittedSilenceFlag || (now - lastEmitUptime) >= 0.045 {
            lastEmittedText = combined
            lastEmittedSilenceFlag = micAppearsSilent
            lastEmitUptime = now
            emit(DictationSnapshot(
                phase: .listening,
                liveText: combined,
                audioLevel: level,
                language: activeSession?.language ?? activeSettings.language,
                elapsedSeconds: totalElapsedSeconds,
                isMicrophoneSilent: micAppearsSilent
            ))
        }

        enforceSafetyLimit(at: now)
    }

    // MARK: - Microphone Watchdog

    /// Received audio can run ahead of the clock (buffered while loading) and stops entirely if the
    /// microphone is unplugged, so time-based limits use whichever is further along.
    private func elapsedSeconds(at now: TimeInterval) -> Double {
        max(totalElapsedSeconds, now - listeningSinceUptime)
    }

    private func microphoneAppearsSilent(at now: TimeInterval) -> Bool {
        let lastAudio = pendingLock.withLock { lastAudioUptime }
        if hasDetectedAudioSignal {
            return now - lastAudio >= stalledAudioThresholdSeconds
        }
        return elapsedSeconds(at: now) >= silentWarningThresholdSeconds
    }

    private func enforceSafetyLimit(at now: TimeInterval) {
        guard elapsedSeconds(at: now) >= maxTotalRecordingSeconds, !safetyStopFired else { return }
        safetyStopFired = true
        onSafetyLimitReached?()
    }

    /// `processAudioBatch` only runs while audio arrives; this covers a microphone that delivers nothing.
    private func startWatchdog() {
        stopWatchdog()
        listeningSinceUptime = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.checkMicrophone() }
        watchdog = timer
        timer.resume()
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }

    private func checkMicrophone() {
        guard isListening else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let silent = microphoneAppearsSilent(at: now)
        if silent != lastEmittedSilenceFlag {
            lastEmittedSilenceFlag = silent
            lastEmitUptime = now
            emit(DictationSnapshot(
                phase: .listening,
                liveText: combinedLiveText(),
                audioLevel: 0,
                language: activeSession?.language ?? activeSettings.language,
                elapsedSeconds: totalElapsedSeconds,
                isMicrophoneSilent: silent
            ))
        }
        enforceSafetyLimit(at: now)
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
            // Flush any final coalesced samples captured right before stop() was pressed.
            self.drainPendingAudio()
            let activeForFinish = self.activeSession ?? session
            self.isListening = false
            self.stopWatchdog()
            self.discardPendingAudio(for: self.activeSessionID)
            self.emit(DictationSnapshot(
                phase: .finalizing,
                liveText: self.combinedLiveText(),
                audioLevel: 0,
                language: activeForFinish.language,
                elapsedSeconds: self.totalElapsedSeconds
            ))

            _ = activeForFinish.finish()
            let lastSegment = activeForFinish.committedText
            if !lastSegment.isEmpty {
                self.rotatedSegments.append(lastSegment)
            }
            let rawFinal = self.rotatedSegments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let finalText = (self.activeSettings.appendTrailingSpace && !rawFinal.isEmpty) ? (rawFinal + " ") : rawFinal

            self.activeSession = nil
            self.rotatedSegments.removeAll(keepingCapacity: true)
            self.emit(DictationSnapshot(phase: .idle, liveText: "", audioLevel: 0, language: self.activeSettings.language, elapsedSeconds: 0))
            self.scheduleIdleUnload(after: self.activeSettings.idleUnloadSeconds)
            completion(finalText)
        }
    }

    /// Aborts the current session without emitting text.
    public func cancelSession() {
        pendingLock.withLock { pendingAudio[newestSessionID] = nil }
        workQueue.async { [weak self] in
            guard let self else { return }
            self.isListening = false
            self.stopWatchdog()
            self.activeSession = nil
            self.rotatedSegments.removeAll(keepingCapacity: true)
            self.emit(DictationSnapshot(phase: .idle, liveText: "", audioLevel: 0, language: self.activeSettings.language, elapsedSeconds: 0))
            self.scheduleIdleUnload(after: self.activeSettings.idleUnloadSeconds)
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

    private func scheduleIdleUnload(after timeout: Double) {
        cancelIdleUnload()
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
