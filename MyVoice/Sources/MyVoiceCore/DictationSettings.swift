import Foundation
import TinyASRSwift

/// Global keyboard trigger options for starting/stopping dictation from any macOS app.
public enum DictationTrigger: String, CaseIterable, Equatable, Sendable, Codable {
    /// Press Left ⌘ + Right ⌘ simultaneously (toggle start/stop).
    case bothCommands
    /// Press Left ⌥ + Right ⌥ simultaneously (toggle start/stop).
    case bothOptions
    /// Double-tap Right ⌥ quickly (one-handed toggle start/stop).
    case doubleTapRightOption
    /// Hold Right ⌥ while speaking, release to paste (Push-to-Talk).
    case holdRightOption
    /// Classic Control + Option + Space (toggle start/stop).
    case controlOptionSpace

    public var shortLabel: String {
        switch self {
        case .bothCommands: return "⌘ + ⌘"
        case .bothOptions: return "⌥ + ⌥"
        case .doubleTapRightOption: return "⌥ Der ×2"
        case .holdRightOption: return "Mantener ⌥ Der"
        case .controlOptionSpace: return "⌃⌥Espacio"
        }
    }

    public var menuDescription: String {
        switch self {
        case .bothCommands: return "Ambos Command a la vez (⌘ Izq + ⌘ Der)"
        case .bothOptions: return "Ambos Option a la vez (⌥ Izq + ⌥ Der)"
        case .doubleTapRightOption: return "Doble toque en Option derecho (⌥ Der ×2)"
        case .holdRightOption: return "Mantener Option derecho (Push-to-Talk)"
        case .controlOptionSpace: return "Control + Option + Espacio (⌃⌥Espacio)"
        }
    }

    public var stopHint: String {
        switch self {
        case .holdRightOption: return "Suelta ⌥ Der para insertar"
        default: return "\(shortLabel) para insertar"
        }
    }

    public var isPushToTalk: Bool {
        self == .holdRightOption
    }
}

/// Visual appearance theme for the floating My-Voice dictation HUD.
public enum DictationAppearance: String, CaseIterable, Equatable, Sendable, Codable {
    /// Translucent Apple Glass frosted material with specular rim.
    case glass
    /// Matte anodized titanium dark capsule.
    case dark
    /// Warm tactile porcelain light capsule.
    case light

    public var displayName: String {
        switch self {
        case .glass: return "Traslúcido (Apple Glass)"
        case .dark: return "Oscuro (Titanio)"
        case .light: return "Claro (Porcelana)"
        }
    }

    public var shortName: String {
        switch self {
        case .glass: return "Apple Glass"
        case .dark: return "Oscuro"
        case .light: return "Claro"
        }
    }
}

/// Screen placement strategy for the floating My-Voice dictation HUD.
public enum HUDPosition: String, CaseIterable, Equatable, Sendable, Codable {
    /// Bottom center above the Dock (default).
    case bottomCenter
    /// Top center directly below the menu bar / notch.
    case topCenter
    /// Anchors near the current mouse cursor when dictation begins.
    case followCursor
    /// Remembers the exact spot where the user dragged the HUD manually.
    case custom

    public var displayName: String {
        switch self {
        case .bottomCenter: return "Abajo centrado"
        case .topCenter: return "Arriba (bajo el notch)"
        case .followCursor: return "Seguir al cursor"
        case .custom: return "Posición personalizada (arrastrado)"
        }
    }

    /// Presets selectable directly by the user (`.custom` is activated automatically when dragging).
    public static var standardPresets: [HUDPosition] {
        [.bottomCenter, .topCenter, .followCursor]
    }
}

/// User-configurable preferences for My-Voice, persisted in UserDefaults.
public struct DictationSettings: Equatable, Sendable, Codable {
    /// Active recognition language code within the loaded pack (e.g. `"es"`, `"en"`, `"it"`, `"pt"`).
    public var language: String
    /// Model pack name inside `TinyASRModelStore` (default `"en-es-it-pt"`).
    public var modelPackName: String
    /// Global keyboard trigger mode (default: Left ⌘ + Right ⌘ simultaneously).
    public var trigger: DictationTrigger
    /// Personal dictionary / proper nouns boosted during beam search via Context Biasing.
    public var personalDictionary: [String]
    /// Context biasing bonus strength (`0` = library default ~1.3–1.5).
    public var contextScore: Float
    /// Beam width for full-context second pass (`4` = high accuracy, `1` = greedy fastest).
    public var beamWidth: UInt32
    /// Whether to append a trailing space when inserting text at the cursor.
    public var appendTrailingSpace: Bool
    /// Play subtle system audio cues when starting/stopping dictation.
    public var playSounds: Bool
    /// Maximum single continuous session length before auto-committing & rotating (guards Issues #72/#127).
    public var maxSessionSeconds: Double
    /// Automatically unload the model from RAM after this many idle seconds (`0` = keep loaded).
    public var idleUnloadSeconds: Double
    /// Optional explicit input microphone UID (`nil` = automatic selection).
    public var preferredMicrophoneUID: String?
    /// In automatic mode, prefer the built-in Mac mic over Bluetooth headsets (AirPods HFP).
    public var avoidBluetoothMic: Bool
    /// Read active window title + up to 500 chars before caret (excluding password fields) as Context Biasing.
    public var useLiveWindowContext: Bool
    /// Visual theme of the floating dictation HUD (Apple Glass, Dark Titanium, or Light Porcelain).
    public var appearance: DictationAppearance
    /// Screen position preset for the floating HUD (or `.custom` after dragging it manually).
    public var hudPosition: HUDPosition
    /// Normalized horizontal anchor `[0, 1]` inside the active screen's `visibleFrame` when `hudPosition == .custom`.
    public var customHUDX: Double?
    /// Normalized vertical anchor `[0, 1]` inside the active screen's `visibleFrame` when `hudPosition == .custom`.
    public var customHUDY: Double?
    /// When enabled, collapses the HUD into an ultra-compact mini-pill (waveform + send button only).
    public var compactHUD: Bool
    /// Subtle trackpad haptic pulse (`NSHapticFeedbackManager`) on dictation start, insert, and cancel.
    public var playHaptics: Bool

    public static let defaultDictionary: [String] = [
        "MandaLemon",
        "My-Sound",
        "TinyASR",
        "My-Voice",
        "Antigravity",
        "Swift",
        "Bun",
        "FFmpeg",
        "WhatsApp",
        "GitHub"
    ]

    public init(
        language: String = "es",
        modelPackName: String = "en-es-it-pt",
        trigger: DictationTrigger = .bothCommands,
        personalDictionary: [String] = DictationSettings.defaultDictionary,
        contextScore: Float = 0,
        beamWidth: UInt32 = 4,
        appendTrailingSpace: Bool = false,
        playSounds: Bool = true,
        maxSessionSeconds: Double = 150,
        idleUnloadSeconds: Double = 300,
        preferredMicrophoneUID: String? = nil,
        avoidBluetoothMic: Bool = true,
        useLiveWindowContext: Bool = true,
        appearance: DictationAppearance = .glass,
        hudPosition: HUDPosition = .bottomCenter,
        customHUDX: Double? = nil,
        customHUDY: Double? = nil,
        compactHUD: Bool = false,
        playHaptics: Bool = true
    ) {
        self.language = language
        self.modelPackName = modelPackName
        self.trigger = trigger
        self.personalDictionary = personalDictionary
        self.contextScore = contextScore
        self.beamWidth = beamWidth
        self.appendTrailingSpace = appendTrailingSpace
        self.playSounds = playSounds
        self.maxSessionSeconds = maxSessionSeconds
        self.idleUnloadSeconds = idleUnloadSeconds
        self.preferredMicrophoneUID = preferredMicrophoneUID
        self.avoidBluetoothMic = avoidBluetoothMic
        self.useLiveWindowContext = useLiveWindowContext
        self.appearance = appearance
        self.hudPosition = hudPosition
        self.customHUDX = customHUDX
        self.customHUDY = customHUDY
        self.compactHUD = compactHUD
        self.playHaptics = playHaptics
    }

    private enum CodingKeys: String, CodingKey {
        case language, modelPackName, trigger, personalDictionary, contextScore,
             beamWidth, appendTrailingSpace, playSounds, maxSessionSeconds, idleUnloadSeconds,
             preferredMicrophoneUID, avoidBluetoothMic, useLiveWindowContext, appearance,
             hudPosition, customHUDX, customHUDY, compactHUD, playHaptics
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.language = try c.decodeIfPresent(String.self, forKey: .language) ?? "es"
        self.modelPackName = try c.decodeIfPresent(String.self, forKey: .modelPackName) ?? "en-es-it-pt"
        self.trigger = try c.decodeIfPresent(DictationTrigger.self, forKey: .trigger) ?? .bothCommands
        self.personalDictionary = try c.decodeIfPresent([String].self, forKey: .personalDictionary) ?? Self.defaultDictionary
        self.contextScore = try c.decodeIfPresent(Float.self, forKey: .contextScore) ?? 0
        self.beamWidth = try c.decodeIfPresent(UInt32.self, forKey: .beamWidth) ?? 4
        self.appendTrailingSpace = try c.decodeIfPresent(Bool.self, forKey: .appendTrailingSpace) ?? false
        self.playSounds = try c.decodeIfPresent(Bool.self, forKey: .playSounds) ?? true
        self.maxSessionSeconds = try c.decodeIfPresent(Double.self, forKey: .maxSessionSeconds) ?? 150
        self.idleUnloadSeconds = try c.decodeIfPresent(Double.self, forKey: .idleUnloadSeconds) ?? 300
        self.preferredMicrophoneUID = try c.decodeIfPresent(String.self, forKey: .preferredMicrophoneUID)
        self.avoidBluetoothMic = try c.decodeIfPresent(Bool.self, forKey: .avoidBluetoothMic) ?? true
        self.useLiveWindowContext = try c.decodeIfPresent(Bool.self, forKey: .useLiveWindowContext) ?? true
        self.appearance = try c.decodeIfPresent(DictationAppearance.self, forKey: .appearance) ?? .glass
        self.hudPosition = try c.decodeIfPresent(HUDPosition.self, forKey: .hudPosition) ?? .bottomCenter
        self.customHUDX = try c.decodeIfPresent(Double.self, forKey: .customHUDX)
        self.customHUDY = try c.decodeIfPresent(Double.self, forKey: .customHUDY)
        self.compactHUD = try c.decodeIfPresent(Bool.self, forKey: .compactHUD) ?? false
        self.playHaptics = try c.decodeIfPresent(Bool.self, forKey: .playHaptics) ?? true
    }

    /// Builds the `TinyASRContext` combining `personalDictionary` with optional live window/caret context.
    public func buildContext(live: LiveCaretContext? = nil) -> TinyASRContext? {
        CaretSpacingLogic.buildMergedContext(
            dictionary: personalDictionary,
            windowTitle: useLiveWindowContext ? live?.windowTitle : nil,
            textBeforeCaret: useLiveWindowContext ? live?.textBeforeCaret : nil,
            score: contextScore
        )
    }
}

/// Simple JSON-backed store for `DictationSettings` in `UserDefaults`.
public final class DictationSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    private var cached: DictationSettings

    public init(defaults: UserDefaults = .standard, key: String = "com.myvoice.settings.v1") {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(DictationSettings.self, from: data) {
            self.cached = decoded
        } else {
            self.cached = DictationSettings()
        }
    }

    public var current: DictationSettings {
        lock.withLock { cached }
    }

    public func update(_ transform: (inout DictationSettings) -> Void) -> DictationSettings {
        let updated: DictationSettings = lock.withLock {
            transform(&cached)
            return cached
        }
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: key)
        }
        return updated
    }
}

/// Stores the most recent dictations locally (capped at `maxItems`) for quick re-copying from the menu bar.
public final class DictationHistoryStore: @unchecked Sendable {
    public struct Entry: Equatable, Sendable, Codable, Identifiable {
        public let id: UUID
        public let text: String
        public let timestamp: Date

        public init(id: UUID = UUID(), text: String, timestamp: Date = Date()) {
            self.id = id
            self.text = text
            self.timestamp = timestamp
        }
    }

    private let defaults: UserDefaults
    private let key: String
    private let maxItems: Int
    private let lock = NSLock()
    private var entries: [Entry]

    public init(
        defaults: UserDefaults = .standard,
        key: String = "com.myvoice.history.v1",
        maxItems: Int = 10
    ) {
        self.defaults = defaults
        self.key = key
        self.maxItems = max(1, maxItems)
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            self.entries = Array(decoded.prefix(self.maxItems))
        } else {
            self.entries = []
        }
    }

    public var items: [Entry] {
        lock.withLock { entries }
    }

    public func record(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let updated: [Entry] = lock.withLock {
            entries.removeAll { $0.text == trimmed }
            entries.insert(Entry(text: trimmed), at: 0)
            if entries.count > maxItems {
                entries = Array(entries.prefix(maxItems))
            }
            return entries
        }
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: key)
        }
    }

    public func clear() {
        lock.withLock { entries.removeAll() }
        defaults.removeObject(forKey: key)
    }
}

/// Abstraction for where dictated text is delivered (macOS cursor today; extensible to Samsung TV / clipboard).
public protocol TextOutputDestination: Sendable {
    var displayName: String { get }
    @MainActor func deliver(_ text: String) -> TextDeliveryOutcome
}

public enum TextDeliveryOutcome: Equatable, Sendable {
    case inserted
    /// Inserted, but the previous clipboard was too large to save and restore.
    case insertedWithoutClipboardRestore
    case copiedToClipboard(reason: String)
    case empty
    case failed(String)
}
