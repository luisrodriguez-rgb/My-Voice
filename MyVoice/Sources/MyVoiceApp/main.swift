import AVFoundation
import Cocoa
import SwiftUI
import TinyASRSwift
import MyVoiceCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settingsStore = DictationSettingsStore()
    private let historyStore = DictationHistoryStore()
    private let modelStore = TinyASRModelStore.sharedOrBundled()
    private lazy var coordinator = DictationCoordinator(modelStore: modelStore, settingsStore: settingsStore)
    private let audioCapture = AudioCaptureEngine()
    private let hotKeyManager = GlobalHotKeyManager()
    private let hud = DictationHUDPanel()
    private let feedback = FeedbackEngine()
    private let destination: TextOutputDestination = MacCursorDestination()

    private var statusItem: NSStatusItem!
    private var toggleMenuItem: NSMenuItem!
    private var appearanceMenu: NSMenu!
    private var compactHUDMenuItem: NSMenuItem!
    private var positionMenu: NSMenu!
    private var microphoneMenu: NSMenu!
    private var historyMenu: NSMenu!
    private var preferencesWindow: NSWindow?
    private var preferencesVM: PreferencesViewModel?
    private var transcriptionWindow: NSWindow?
    private var escapeMonitor: Any?
    private var isRecording = false
    /// `true` for the few milliseconds between stopping and the last microphone buffer arriving.
    private var isDrainingAudio = false
    private var sessionGeneration: UInt64 = 0
    private var activeStartContext = LiveCaretContext()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMenuBar()
        setupHUDCallbacks()
        setupCoordinatorCallbacks()
        let current = settingsStore.current
        applyTrigger(current.trigger)
        applyHUDSettings(current)

        // Warm up the model silently in the background so the very first trigger press is instant.
        coordinator.preloadModel { _ in }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopEscapeMonitor()
        audioCapture.stop()
        hotKeyManager.unregister()
    }

    // MARK: - Setup

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(recording: false)

        let menu = NSMenu()

        toggleMenuItem = NSMenuItem(
            title: startMenuTitle(),
            action: #selector(toggleDictationAction),
            keyEquivalent: ""
        )
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        let transcribeItem = NSMenuItem(title: "Transcribir audio o video…", action: #selector(openTranscriptionAction), keyEquivalent: "")
        transcribeItem.target = self
        menu.addItem(transcribeItem)

        menu.addItem(.separator())

        let langSubmenu = NSMenu()
        for (code, title) in [("es", "Español"), ("en", "English"), ("it", "Italiano"), ("pt", "Português")] {
            let item = NSMenuItem(title: title, action: #selector(selectLanguageAction(_:)), keyEquivalent: "")
            item.representedObject = code
            item.target = self
            item.state = (settingsStore.current.language == code) ? .on : .off
            langSubmenu.addItem(item)
        }
        let langParent = NSMenuItem(title: "Idioma", action: nil, keyEquivalent: "")
        langParent.submenu = langSubmenu
        menu.addItem(langParent)

        appearanceMenu = NSMenu()
        for mode in DictationAppearance.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectAppearanceAction(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.target = self
            item.state = (settingsStore.current.appearance == mode) ? .on : .off
            appearanceMenu.addItem(item)
        }
        appearanceMenu.addItem(.separator())

        compactHUDMenuItem = NSMenuItem(title: "Modo compacto (mini-píldora)", action: #selector(toggleCompactHUDAction), keyEquivalent: "")
        compactHUDMenuItem.target = self
        compactHUDMenuItem.state = settingsStore.current.compactHUD ? .on : .off
        appearanceMenu.addItem(compactHUDMenuItem)

        positionMenu = NSMenu()
        let positionParent = NSMenuItem(title: "Posición en pantalla", action: nil, keyEquivalent: "")
        positionParent.submenu = positionMenu
        appearanceMenu.addItem(positionParent)
        rebuildPositionMenu()

        appearanceMenu.addItem(.separator())
        let previewItem = NSMenuItem(title: "Probar HUD en pantalla", action: #selector(previewHUDAction), keyEquivalent: "")
        previewItem.target = self
        appearanceMenu.addItem(previewItem)

        let appearanceParent = NSMenuItem(title: "Apariencia del HUD", action: nil, keyEquivalent: "")
        appearanceParent.submenu = appearanceMenu
        menu.addItem(appearanceParent)

        microphoneMenu = NSMenu()
        microphoneMenu.delegate = self
        let micParent = NSMenuItem(title: "Micrófono", action: nil, keyEquivalent: "")
        micParent.submenu = microphoneMenu
        menu.addItem(micParent)
        rebuildMicrophoneMenu()

        historyMenu = NSMenu()
        let historyParent = NSMenuItem(title: "Historial reciente", action: nil, keyEquivalent: "")
        historyParent.submenu = historyMenu
        menu.addItem(historyParent)
        rebuildHistoryMenu()

        menu.addItem(.separator())

        let prefsItem = NSMenuItem(title: "Preferencias y Diccionario...", action: #selector(openPreferencesAction), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let quitItem = NSMenuItem(title: "Salir de My-Voice", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func setupHUDCallbacks() {
        hud.onStopTapped = { [weak self] in
            self?.stopDictationAndInsert()
        }
        hud.onCancelTapped = { [weak self] in
            self?.cancelDictation()
        }
        hud.onCustomPositionChanged = { [weak self] normX, normY in
            guard let self else { return }
            let updated = self.settingsStore.update { s in
                s.hudPosition = .custom
                s.customHUDX = normX
                s.customHUDY = normY
            }
            self.rebuildPositionMenu(current: updated.hudPosition)
            self.preferencesVM?.reloadFromStore()
        }
    }

    private func setupCoordinatorCallbacks() {
        coordinator.onSnapshot = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.hud.update(snapshot: snapshot)
            }
        }
        coordinator.onSafetyLimitReached = { [weak self] in
            Task { @MainActor [weak self] in
                self?.stopDictationAndInsert()
            }
        }
    }

    private func applyTrigger(_ trigger: DictationTrigger) {
        hud.viewModel.trigger = trigger
        toggleMenuItem?.title = isRecording ? stopMenuTitle() : startMenuTitle()
        hotKeyManager.configure(
            trigger: trigger,
            onToggle: { [weak self] in self?.toggleDictation() },
            onHoldStart: { [weak self] in
                guard let self, !self.isRecording else { return }
                self.startDictation()
            },
            onHoldEnd: { [weak self] in
                guard let self, self.isRecording else { return }
                self.stopDictationAndInsert()
            },
            onHoldCancel: { [weak self] in
                guard let self, self.isRecording else { return }
                self.cancelDictation()
            }
        )
    }

    private func applyHUDSettings(_ settings: DictationSettings) {
        hud.viewModel.appearance = settings.appearance
        hud.viewModel.compactMode = settings.compactHUD
        hud.applyPlacement(
            position: settings.hudPosition,
            customX: settings.customHUDX,
            customY: settings.customHUDY
        )

        if let appearanceMenu {
            for item in appearanceMenu.items {
                if let raw = item.representedObject as? String {
                    item.state = (raw == settings.appearance.rawValue) ? .on : .off
                }
            }
        }
        compactHUDMenuItem?.state = settings.compactHUD ? .on : .off
        rebuildPositionMenu(current: settings.hudPosition)
        preferencesVM?.reloadFromStore()
    }

    private func rebuildPositionMenu(current: HUDPosition? = nil) {
        guard let positionMenu else { return }
        let activePos = current ?? settingsStore.current.hudPosition
        positionMenu.removeAllItems()

        for pos in HUDPosition.standardPresets {
            let item = NSMenuItem(title: pos.displayName, action: #selector(selectHUDPositionAction(_:)), keyEquivalent: "")
            item.representedObject = pos.rawValue
            item.target = self
            item.state = (activePos == pos) ? .on : .off
            positionMenu.addItem(item)
        }
        if activePos == .custom {
            positionMenu.addItem(.separator())
            let customItem = NSMenuItem(title: HUDPosition.custom.displayName, action: nil, keyEquivalent: "")
            customItem.state = .on
            customItem.isEnabled = false
            positionMenu.addItem(customItem)
        }
    }

    private func startMenuTitle() -> String {
        "Iniciar dictado (\(settingsStore.current.trigger.shortLabel))"
    }

    private func stopMenuTitle() -> String {
        "Detener e insertar (\(settingsStore.current.trigger.shortLabel))"
    }

    // MARK: - Dictation Lifecycle

    private func toggleDictation() {
        if isRecording {
            stopDictationAndInsert()
        } else {
            startDictation()
        }
    }

    private func startDictation() {
        guard !isRecording, !isDrainingAudio else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginCaptureAndSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    if granted {
                        self?.beginCaptureAndSession()
                    } else {
                        self?.hud.showTransientBanner("Activa el permiso de micrófono en Preferencias.")
                    }
                }
            }
        default:
            hud.showTransientBanner("Permiso de micrófono denegado. Ábrelo en Preferencias.")
            openPreferences()
        }
    }

    private func beginCaptureAndSession() {
        isRecording = true
        sessionGeneration &+= 1
        let expectedGen = sessionGeneration

        let currentSettings = settingsStore.current
        let liveContext = CaretContextReader.captureFrontmostContext(
            readsWindowText: currentSettings.useLiveWindowContext
        )
        activeStartContext = liveContext
        let preferredMicID = MicrophoneCatalog.resolvePreferredDeviceID(
            preferredUID: currentSettings.preferredMicrophoneUID,
            avoidBluetooth: currentSettings.avoidBluetoothMic
        )

        updateStatusIcon(recording: true)
        toggleMenuItem.title = stopMenuTitle()
        startEscapeMonitor()

        // Open the microphone before loading the model: the coordinator keeps the first words until it is ready.
        do {
            let coord = coordinator
            try audioCapture.start(preferredDeviceID: preferredMicID) { chunk in
                coord.feedAudio(chunk.samples16k, level: chunk.level)
            }
        } catch {
            resetRecordingUI()
            hud.showTransientBanner(error.localizedDescription, duration: 3.5)
            return
        }

        coordinator.beginSession(liveContext: liveContext) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.sessionGeneration == expectedGen else { return }
                if case .failure(let error) = result {
                    self.resetRecordingUI()
                    self.audioCapture.stop()
                    self.hud.showTransientBanner(error.localizedDescription, duration: 4.0)
                }
            }
        }

        // Cue only once the microphone is really open, so speaking right after it is safe.
        feedback.play(.start, soundEnabled: currentSettings.playSounds, hapticsEnabled: currentSettings.playHaptics)
    }

    private func stopDictationAndInsert() {
        guard isRecording else { return }
        sessionGeneration &+= 1
        resetRecordingUI()

        isDrainingAudio = true
        audioCapture.finish { [weak self] in
            Task { @MainActor [weak self] in
                self?.isDrainingAudio = false
                self?.finishSessionAndInsert()
            }
        }
    }

    private func finishSessionAndInsert() {
        coordinator.finishSession { [weak self] finalText in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !finalText.isEmpty else {
                    self.hud.hide()
                    return
                }

                self.historyStore.record(finalText)
                self.rebuildHistoryMenu()

                let s = self.settingsStore.current
                self.feedback.play(.confirm, soundEnabled: s.playSounds, hapticsEnabled: s.playHaptics)

                // Hide HUD before pasting so the frontmost app cleanly receives ⌘V.
                self.hud.hide()

                let charBefore = CaretContextReader.charBeforeCaretInFrontmostApp() ?? self.activeStartContext.charBeforeCaret
                let textToInsert = CaretSpacingLogic.applyLeadingSpace(to: finalText, charBeforeCaret: charBefore)

                let outcome = self.destination.deliver(textToInsert)
                switch outcome {
                case .inserted:
                    break
                case .insertedWithoutClipboardRestore:
                    self.hud.showTransientBanner("Texto insertado. Lo que tenías copiado era demasiado grande para restaurarlo.", duration: 3.5)
                case .copiedToClipboard(let reason):
                    self.hud.showTransientBanner(reason, duration: 3.5)
                case .empty:
                    break
                case .failed(let msg):
                    self.hud.showTransientBanner(msg, duration: 3.5)
                }
            }
        }
    }

    private func cancelDictation() {
        guard isRecording else { return }
        sessionGeneration &+= 1
        let s = settingsStore.current
        feedback.play(.cancel, soundEnabled: s.playSounds, hapticsEnabled: s.playHaptics)
        resetRecordingUI()
        audioCapture.stop()
        coordinator.cancelSession()
        hud.hide()
    }

    private func resetRecordingUI() {
        isRecording = false
        stopEscapeMonitor()
        updateStatusIcon(recording: false)
        toggleMenuItem.title = startMenuTitle()
    }

    // MARK: - Escape Monitor (while recording)

    private func startEscapeMonitor() {
        stopEscapeMonitor()
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor [weak self] in
                    self?.cancelDictation()
                }
            }
        }
    }

    private func stopEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    // MARK: - NSMenuDelegate (Dynamic Microphone List)

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === microphoneMenu {
            rebuildMicrophoneMenu()
        }
    }

    private func rebuildMicrophoneMenu() {
        microphoneMenu.removeAllItems()
        let selectedUID = settingsStore.current.preferredMicrophoneUID
        let avoidBT = settingsStore.current.avoidBluetoothMic

        let autoTitle = avoidBT ? "Automático (evitar Bluetooth HFP)" : "Automático (predeterminado del sistema)"
        let autoItem = NSMenuItem(title: autoTitle, action: #selector(selectMicrophoneAction(_:)), keyEquivalent: "")
        autoItem.representedObject = ""
        autoItem.target = self
        autoItem.state = (selectedUID == nil || selectedUID?.isEmpty == true) ? .on : .off
        microphoneMenu.addItem(autoItem)
        microphoneMenu.addItem(.separator())

        let inputs = MicrophoneCatalog.availableInputs()
        for dev in inputs {
            var suffix = ""
            if dev.isBuiltIn { suffix = " · Integrado" }
            else if dev.isBluetooth { suffix = " · Bluetooth" }
            let item = NSMenuItem(title: dev.name + suffix, action: #selector(selectMicrophoneAction(_:)), keyEquivalent: "")
            item.representedObject = dev.uid
            item.target = self
            item.state = (selectedUID == dev.uid) ? .on : .off
            microphoneMenu.addItem(item)
        }
    }

    @objc private func selectMicrophoneAction(_ sender: NSMenuItem) {
        let uid = (sender.representedObject as? String) ?? ""
        _ = settingsStore.update { $0.preferredMicrophoneUID = uid.isEmpty ? nil : uid }
        rebuildMicrophoneMenu()
    }

    // MARK: - History & Menu Actions

    private func rebuildHistoryMenu() {
        historyMenu.removeAllItems()
        let entries = historyStore.items
        if entries.isEmpty {
            let empty = NSMenuItem(title: "Sin dictados recientes", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            historyMenu.addItem(empty)
            return
        }

        for entry in entries {
            let singleLine = entry.text.replacingOccurrences(of: "\n", with: " ")
            let preview = singleLine.count > 56 ? String(singleLine.prefix(56)) + "…" : singleLine
            let item = NSMenuItem(title: preview, action: #selector(copyHistoryItemAction(_:)), keyEquivalent: "")
            item.representedObject = entry.text
            item.target = self
            historyMenu.addItem(item)
        }

        historyMenu.addItem(.separator())
        let clearItem = NSMenuItem(title: "Vaciar historial", action: #selector(clearHistoryAction), keyEquivalent: "")
        clearItem.target = self
        historyMenu.addItem(clearItem)
    }

    private func updateStatusIcon(recording: Bool) {
        guard let button = statusItem.button else { return }
        let symbol = recording ? "waveform.circle.fill" : "mic.fill"
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "My-Voice")
        img?.isTemplate = !recording
        button.image = img
        button.contentTintColor = recording ? MyVoicePalette.vermilionNS : nil
    }

    @objc private func toggleDictationAction() {
        toggleDictation()
    }

    @objc private func selectAppearanceAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DictationAppearance(rawValue: raw) else { return }
        let updated = settingsStore.update { $0.appearance = mode }
        applyHUDSettings(updated)
        hud.showThemePreview()
    }

    @objc private func toggleCompactHUDAction() {
        let updated = settingsStore.update { $0.compactHUD.toggle() }
        applyHUDSettings(updated)
        hud.showThemePreview()
    }

    @objc private func selectHUDPositionAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let pos = HUDPosition(rawValue: raw) else { return }
        let updated = settingsStore.update { s in
            s.hudPosition = pos
            if pos != .custom {
                s.customHUDX = nil
                s.customHUDY = nil
            }
        }
        applyHUDSettings(updated)
        hud.showThemePreview()
    }

    @objc private func previewHUDAction() {
        hud.showThemePreview()
    }

    @objc private func selectLanguageAction(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        _ = settingsStore.update { $0.language = code }
        if let submenu = sender.menu {
            for item in submenu.items {
                item.state = ((item.representedObject as? String) == code) ? .on : .off
            }
        }
    }

    @objc private func copyHistoryItemAction(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String, !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        hud.showTransientBanner("Copiado al portapapeles.")
    }

    @objc private func clearHistoryAction() {
        historyStore.clear()
        rebuildHistoryMenu()
    }

    @objc private func openPreferencesAction() {
        openPreferences()
    }

    @objc private func openTranscriptionAction() {
        if transcriptionWindow == nil {
            let vm = FileTranscriptionViewModel(modelStore: modelStore) { [settingsStore] in settingsStore.current }
            let window = NSWindow(contentViewController: NSHostingController(rootView: FileTranscriptionView(vm: vm)))
            window.title = "Transcribir audio o video"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 560, height: 420))
            window.isReleasedWhenClosed = false
            window.center()
            transcriptionWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        transcriptionWindow?.makeKeyAndOrderFront(nil)
    }

    private func openPreferences() {
        if let existing = preferencesWindow {
            preferencesVM?.reloadFromStore()
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let vm = PreferencesViewModel(
            store: settingsStore,
            onTriggerChanged: { [weak self] newTrigger in
                self?.applyTrigger(newTrigger)
            },
            onHUDSettingsChanged: { [weak self] updated in
                self?.applyHUDSettings(updated)
            },
            onPreviewHUD: { [weak self] in
                self?.hud.showThemePreview()
            }
        )
        self.preferencesVM = vm
        let hosting = NSHostingController(rootView: PreferencesView(vm: vm))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Preferencias de My-Voice"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()

        preferencesWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
