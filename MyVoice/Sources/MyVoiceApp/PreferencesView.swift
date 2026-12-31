import AVFoundation
import ServiceManagement
import SwiftUI
import TinyASRSwift
import MyVoiceCore

@MainActor
final class PreferencesViewModel: ObservableObject {
    private let store: DictationSettingsStore
    private let onTriggerChanged: @MainActor (DictationTrigger) -> Void
    private let onHUDSettingsChanged: @MainActor (DictationSettings) -> Void
    private let onPreviewHUD: @MainActor () -> Void

    @Published var settings: DictationSettings
    @Published var newWord: String = ""
    @Published var micAuthorized: Bool = false
    @Published var accessibilityGranted: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var loginItemMessage: String?

    let availableLanguages: [(code: String, label: String)] = [
        ("es", "Español"),
        ("en", "English"),
        ("it", "Italiano"),
        ("pt", "Português")
    ]

    init(
        store: DictationSettingsStore,
        onTriggerChanged: @escaping @MainActor (DictationTrigger) -> Void,
        onHUDSettingsChanged: @escaping @MainActor (DictationSettings) -> Void,
        onPreviewHUD: @escaping @MainActor () -> Void
    ) {
        self.store = store
        self.onTriggerChanged = onTriggerChanged
        self.onHUDSettingsChanged = onHUDSettingsChanged
        self.onPreviewHUD = onPreviewHUD
        self.settings = store.current
        refreshPermissions()
        refreshLaunchAtLogin()
    }

    func refreshPermissions() {
        micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        accessibilityGranted = MacCursorDestination.isAccessibilityGranted
    }

    func refreshLaunchAtLogin() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLogin()
        } catch {
            refreshLaunchAtLogin()
            loginItemMessage = "Instala My-Voice en /Applications para activar el inicio automático."
        }
    }

    func persist(triggerDidChange: Bool = false, hudDidChange: Bool = false) {
        let updated = store.update { current in
            current = settings
        }
        if triggerDidChange {
            onTriggerChanged(updated.trigger)
        }
        if hudDidChange {
            onHUDSettingsChanged(updated)
        }
    }

    func previewHUD() {
        onPreviewHUD()
    }

    func reloadFromStore() {
        settings = store.current
    }

    func addWord() {
        let trimmed = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !settings.personalDictionary.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            settings.personalDictionary.append(trimmed)
            persist()
        }
        newWord = ""
    }

    func removeWord(_ word: String) {
        settings.personalDictionary.removeAll { $0 == word }
        persist()
    }

    func resetDefaultDictionary() {
        settings.personalDictionary = DictationSettings.defaultDictionary
        persist()
    }
}

struct PreferencesView: View {
    @ObservedObject var vm: PreferencesViewModel

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }

            dictionaryTab
                .tabItem { Label("Diccionario", systemImage: "text.book.closed") }

            permissionsTab
                .tabItem { Label("Permisos", systemImage: "lock.shield") }
        }
        .padding(18)
        .frame(width: 575, height: 660)
        .tint(MyVoicePalette.vermilion)
        .onAppear {
            vm.reloadFromStore()
            vm.refreshPermissions()
            vm.refreshLaunchAtLogin()
        }
    }

    private var generalTab: some View {
        Form {
            Section("Apariencia y posición del HUD") {
                Picker("Estilo visual", selection: $vm.settings.appearance) {
                    ForEach(DictationAppearance.allCases, id: \.self) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: vm.settings.appearance) { _ in
                    vm.persist(hudDidChange: true)
                }

                VStack(spacing: 10) {
                    ZStack {
                        previewBackdrop
                        DictationCapsuleView(
                            appearance: vm.settings.appearance,
                            compactMode: vm.settings.compactHUD,
                            phase: .listening,
                            isMicrophoneSilent: false,
                            statusBanner: nil,
                            headerTitle: "Escuchando · \(vm.settings.trigger.shortLabel)",
                            displayText: "Dictado local en tiempo real, sin nube.",
                            language: vm.settings.language,
                            elapsedSeconds: 12,
                            audioLevel: 0.42,
                            stopHint: vm.settings.trigger.stopHint,
                            isAnimating: true,
                            useRealBehindWindowGlass: false,
                            onStop: nil,
                            onCancel: nil
                        )
                        .scaleEffect(vm.settings.compactHUD ? 1.0 : 0.84)
                    }
                    .frame(height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack {
                        Text("Arrastra el HUD en pantalla para guardar tu propia ubicación.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Probar HUD en pantalla") {
                            vm.previewHUD()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)

                Toggle("Modo compacto (mini-píldora con ondas y botón ↑)", isOn: $vm.settings.compactHUD)
                    .onChange(of: vm.settings.compactHUD) { _ in
                        vm.persist(hudDidChange: true)
                    }

                Picker("Posición en pantalla", selection: $vm.settings.hudPosition) {
                    ForEach(HUDPosition.standardPresets, id: \.self) { pos in
                        Text(pos.displayName).tag(pos)
                    }
                    if vm.settings.hudPosition == .custom {
                        Text(HUDPosition.custom.displayName).tag(HUDPosition.custom)
                    }
                }
                .onChange(of: vm.settings.hudPosition) { newPos in
                    if newPos != .custom {
                        vm.settings.customHUDX = nil
                        vm.settings.customHUDY = nil
                    }
                    vm.persist(hudDidChange: true)
                }
            }

            Section("Activación global") {
                Picker("Atajo de dictado", selection: $vm.settings.trigger) {
                    ForEach(DictationTrigger.allCases, id: \.self) { mode in
                        Text(mode.menuDescription).tag(mode)
                    }
                }
                .onChange(of: vm.settings.trigger) { _ in
                    vm.persist(triggerDidChange: true)
                }

                if vm.settings.trigger != .controlOptionSpace && !vm.accessibilityGranted {
                    Text("Activa el permiso de Accesibilidad para que \(vm.settings.trigger.shortLabel) funcione en cualquier app.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle("Abrir automáticamente al iniciar sesión", isOn: Binding(
                    get: { vm.launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                ))
                if let msg = vm.loginItemMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Reconocimiento") {
                Picker("Idioma de dictado", selection: $vm.settings.language) {
                    ForEach(vm.availableLanguages, id: \.code) { item in
                        Text(item.label).tag(item.code)
                    }
                }
                .onChange(of: vm.settings.language) { _ in vm.persist() }

                Picker("Precisión (Beam)", selection: $vm.settings.beamWidth) {
                    Text("Alta precisión (beam 4)").tag(UInt32(4))
                    Text("Ultra rápido (greedy, beam 1)").tag(UInt32(1))
                }
                .onChange(of: vm.settings.beamWidth) { _ in vm.persist() }

                Toggle("Agregar espacio al final al insertar", isOn: $vm.settings.appendTrailingSpace)
                    .onChange(of: vm.settings.appendTrailingSpace) { _ in vm.persist() }

                Toggle("Contexto automático (título de ventana y texto previo)", isOn: $vm.settings.useLiveWindowContext)
                    .onChange(of: vm.settings.useLiveWindowContext) { _ in vm.persist() }

                Toggle("Evitar micrófono Bluetooth (AirPods HFP) en modo automático", isOn: $vm.settings.avoidBluetoothMic)
                    .onChange(of: vm.settings.avoidBluetoothMic) { _ in vm.persist() }

                Toggle("Micro-sonidos propios al iniciar, insertar y cancelar", isOn: $vm.settings.playSounds)
                    .onChange(of: vm.settings.playSounds) { _ in vm.persist() }

                Toggle("Respuesta háptica sutil en trackpad", isOn: $vm.settings.playHaptics)
                    .onChange(of: vm.settings.playHaptics) { _ in vm.persist() }

                Picker("Liberar modelo de RAM en reposo", selection: $vm.settings.idleUnloadSeconds) {
                    Text("Nunca (arranque instantáneo)").tag(Double(0))
                    Text("Tras 5 minutos").tag(Double(300))
                    Text("Tras 15 minutos").tag(Double(900))
                }
                .onChange(of: vm.settings.idleUnloadSeconds) { _ in vm.persist() }
            }
        }
        .formStyle(.grouped)
    }

    private var dictionaryTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Palabras propias, marcas y términos técnicos (Context Biasing)")
                .font(.headline)
            Text("TinyASR priorizará estas palabras durante el dictado para evitar errores en nombres propios como MandaLemon, Antigravity o Bun.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                TextField("Agregar palabra o frase...", text: $vm.newWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { vm.addWord() }
                Button("Agregar") { vm.addWord() }
                    .disabled(vm.newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            List {
                ForEach(vm.settings.personalDictionary, id: \.self) { word in
                    HStack {
                        Text(word)
                        Spacer()
                        Button {
                            vm.removeWord(word)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack {
                Text("\(vm.settings.personalDictionary.count) términos activos (máx. 32 usados por sesión)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Restablecer sugeridos") { vm.resetDefaultDictionary() }
                    .controlSize(.small)
            }
        }
    }

    private var permissionsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            permissionRow(
                title: "Micrófono",
                description: "Necesario para capturar tu voz localmente (nunca se envía a internet).",
                granted: vm.micAuthorized,
                actionTitle: "Solicitar / Abrir Ajustes"
            ) {
                AVCaptureDevice.requestAccess(for: .audio) { _ in
                    Task { @MainActor in vm.refreshPermissions() }
                }
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    NSWorkspace.shared.open(url)
                }
            }

            permissionRow(
                title: "Accesibilidad (Atajo global + Pegado automático)",
                description: "Permite detectar ⌘+⌘ / ⌥+⌥ en cualquier app y pegar el texto donde está tu cursor.",
                granted: vm.accessibilityGranted,
                actionTitle: "Abrir Accesibilidad"
            ) {
                MacCursorDestination.requestAccessibilityPrompt()
                MacCursorDestination.openAccessibilitySettings()
            }

            Text("Modelos locales compartidos: \(TinyASRModelStore.shared.directory.path)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Spacer()

            HStack {
                Spacer()
                Button("Actualizar estado") { vm.refreshPermissions() }
            }
        }
    }

    @ViewBuilder
    private var previewBackdrop: some View {
        switch vm.settings.appearance {
        case .glass:
            LinearGradient(
                colors: [
                    Color(red: 0.25, green: 0.22, blue: 0.20),
                    Color(red: 0.12, green: 0.13, blue: 0.16),
                    Color(red: 0.22, green: 0.15, blue: 0.13)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .dark:
            LinearGradient(
                colors: [Color(red: 0.17, green: 0.18, blue: 0.20), Color(red: 0.10, green: 0.10, blue: 0.12)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .light:
            LinearGradient(
                colors: [Color(red: 0.88, green: 0.87, blue: 0.84), Color(red: 0.82, green: 0.81, blue: 0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func permissionRow(
        title: String,
        description: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(description).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(actionTitle, action: action)
                .controlSize(.small)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
