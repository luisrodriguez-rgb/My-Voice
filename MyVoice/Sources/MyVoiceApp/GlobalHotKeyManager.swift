import Carbon
import Cocoa
import MyVoiceCore

/// Handles global macOS triggers for My-Voice:
/// - Left ⌘ + Right ⌘ simultaneously (`bothCommands`)
/// - Left ⌥ + Right ⌥ simultaneously (`bothOptions`)
/// - Double-tap Right ⌥ (`doubleTapRightOption`)
/// - Push-to-Talk holding Right ⌥ (`holdRightOption`)
/// - Classic `⌃⌥Space` via Carbon (`controlOptionSpace`)
@MainActor
final class GlobalHotKeyManager {
    // Official IOKit device-dependent modifier masks (IOKit/hidsystem/IOLLEvent.h)
    private static let leftCommandMask: UInt = 0x0000_0008
    private static let rightCommandMask: UInt = 0x0000_0010
    private static let leftOptionMask: UInt = 0x0000_0020
    private static let rightOptionMask: UInt = 0x0000_0040

    private static let rightOptionKeyCode: UInt16 = 61

    private final class CallbackBox {
        let handler: @MainActor () -> Void
        init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
    }

    private final class CarbonStorage: @unchecked Sendable {
        var hotKeyRef: EventHotKeyRef?
        var eventHandlerRef: EventHandlerRef?
        var boxPtr: UnsafeMutableRawPointer?

        func clear() {
            if let hotKeyRef {
                UnregisterEventHotKey(hotKeyRef)
                self.hotKeyRef = nil
            }
            if let eventHandlerRef {
                RemoveEventHandler(eventHandlerRef)
                self.eventHandlerRef = nil
            }
            if let boxPtr {
                Unmanaged<CallbackBox>.fromOpaque(boxPtr).release()
                self.boxPtr = nil
            }
        }

        deinit { clear() }
    }

    private let carbonStorage = CarbonStorage()
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?

    private var activeTrigger: DictationTrigger = .bothCommands
    private var onToggle: (@MainActor () -> Void)?
    private var onHoldStart: (@MainActor () -> Void)?
    private var onHoldEnd: (@MainActor () -> Void)?
    private var onHoldCancel: (@MainActor () -> Void)?

    // Chord & double-tap & hold state
    private var chordLatched = false
    private var modifierChordWasClean = true
    private var lastInterveningKeyTime: Date = .distantPast
    private var lastRightOptionTapUp: Date?
    private var rightOptionDownTime: Date?
    private var rightOptionWasClean = false
    private var holdDidStart = false
    private var holdStartTimer: Timer?

    func configure(
        trigger: DictationTrigger,
        onToggle: @escaping @MainActor () -> Void,
        onHoldStart: @escaping @MainActor () -> Void,
        onHoldEnd: @escaping @MainActor () -> Void,
        onHoldCancel: @escaping @MainActor () -> Void
    ) {
        unregister()

        self.activeTrigger = trigger
        self.onToggle = onToggle
        self.onHoldStart = onHoldStart
        self.onHoldEnd = onHoldEnd
        self.onHoldCancel = onHoldCancel

        switch trigger {
        case .controlOptionSpace:
            registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))
        case .bothCommands, .bothOptions, .doubleTapRightOption, .holdRightOption:
            installModifierMonitors()
        }
    }

    func unregister() {
        carbonStorage.clear()
        holdStartTimer?.invalidate()
        holdStartTimer = nil

        if let m = globalFlagsMonitor { NSEvent.removeMonitor(m); globalFlagsMonitor = nil }
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m); localFlagsMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }

        chordLatched = false
        lastRightOptionTapUp = nil
        rightOptionDownTime = nil
        rightOptionWasClean = false
        holdDidStart = false
    }

    // MARK: - Modifier Monitors (Global + Local)

    private func installModifierMonitors() {
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let raw = event.modifierFlags.rawValue
            let flags = event.modifierFlags
            let keyCode = event.keyCode
            Task { @MainActor [weak self] in
                self?.handleFlagsChanged(rawFlags: raw, flags: flags, keyCode: keyCode)
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let raw = event.modifierFlags.rawValue
            let flags = event.modifierFlags
            let keyCode = event.keyCode
            self?.handleFlagsChanged(rawFlags: raw, flags: flags, keyCode: keyCode)
            return event
        }

        // Always monitor regular keyDown in modifier-based modes so shortcuts like ⌘C/⌘V/⌥E
        // never accidentally trigger ⌘+⌘, ⌥+⌥, double-tap, or Push-to-Talk.
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleInterveningKeyDown()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleInterveningKeyDown()
            return event
        }
    }

    private func handleInterveningKeyDown() {
        modifierChordWasClean = false
        lastInterveningKeyTime = Date()
        rightOptionWasClean = false
        lastRightOptionTapUp = nil
        holdStartTimer?.invalidate()
        holdStartTimer = nil
        if holdDidStart {
            holdDidStart = false
            onHoldCancel?()
        }
    }

    private func handleFlagsChanged(rawFlags: UInt, flags: NSEvent.ModifierFlags, keyCode: UInt16) {
        // Recover automatically if an older shortcut key-up was missed during app/window switches.
        if !modifierChordWasClean && Date().timeIntervalSince(lastInterveningKeyTime) > 0.45 {
            modifierChordWasClean = true
        }

        switch activeTrigger {
        case .bothCommands:
            let leftDown = (rawFlags & Self.leftCommandMask) != 0
            let rightDown = (rawFlags & Self.rightCommandMask) != 0
            let otherMods = flags.contains(.option) || flags.contains(.control) || flags.contains(.shift)

            if !leftDown && !rightDown {
                chordLatched = false
                modifierChordWasClean = true
                return
            }

            if leftDown && rightDown && !otherMods && modifierChordWasClean {
                if !chordLatched {
                    chordLatched = true
                    onToggle?()
                }
            }

        case .bothOptions:
            let leftDown = (rawFlags & Self.leftOptionMask) != 0
            let rightDown = (rawFlags & Self.rightOptionMask) != 0
            let otherMods = flags.contains(.command) || flags.contains(.control) || flags.contains(.shift)

            if !leftDown && !rightDown {
                chordLatched = false
                modifierChordWasClean = true
                return
            }

            if leftDown && rightDown && !otherMods && modifierChordWasClean {
                if !chordLatched {
                    chordLatched = true
                    onToggle?()
                }
            }

        case .doubleTapRightOption:
            let rightOptDown = (rawFlags & Self.rightOptionMask) != 0
            let otherMods = flags.contains(.command) || flags.contains(.control) || flags.contains(.shift)
                || (rawFlags & Self.leftOptionMask) != 0

            if otherMods {
                rightOptionWasClean = false
                lastRightOptionTapUp = nil
                return
            }

            if keyCode == Self.rightOptionKeyCode {
                if rightOptDown {
                    rightOptionDownTime = Date()
                    rightOptionWasClean = true
                } else {
                    defer {
                        rightOptionDownTime = nil
                        rightOptionWasClean = false
                    }
                    guard rightOptionWasClean,
                          let downAt = rightOptionDownTime,
                          Date().timeIntervalSince(downAt) < 0.35 else {
                        lastRightOptionTapUp = nil
                        return
                    }
                    let now = Date()
                    if let prev = lastRightOptionTapUp, now.timeIntervalSince(prev) < 0.40 {
                        lastRightOptionTapUp = nil
                        onToggle?()
                    } else {
                        lastRightOptionTapUp = now
                    }
                }
            }

        case .holdRightOption:
            let rightOptDown = (rawFlags & Self.rightOptionMask) != 0
            let otherMods = flags.contains(.command) || flags.contains(.control) || flags.contains(.shift)
                || (rawFlags & Self.leftOptionMask) != 0

            if rightOptDown && !otherMods && keyCode == Self.rightOptionKeyCode {
                if rightOptionDownTime == nil {
                    rightOptionDownTime = Date()
                    rightOptionWasClean = true
                    holdDidStart = false
                    holdStartTimer?.invalidate()
                    // Tiny 180 ms delay ignores accidental taps or quick Option+char accents.
                    holdStartTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self, self.rightOptionWasClean, self.rightOptionDownTime != nil else { return }
                            self.holdDidStart = true
                            self.onHoldStart?()
                        }
                    }
                }
            } else if !rightOptDown {
                holdStartTimer?.invalidate()
                holdStartTimer = nil
                rightOptionDownTime = nil
                rightOptionWasClean = false
                if holdDidStart {
                    holdDidStart = false
                    onHoldEnd?()
                }
            } else if otherMods {
                handleInterveningKeyDown()
            }

        case .controlOptionSpace:
            break
        }
    }

    // MARK: - Carbon Fallback (⌃⌥Space)

    private func registerCarbonHotKey(keyCode: UInt32, modifiers: UInt32) {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let toggleHandler = onToggle ?? {}
        let box = CallbackBox(toggleHandler)
        let retained = Unmanaged.passRetained(box).toOpaque()
        carbonStorage.boxPtr = retained

        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let box = Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue()
                MainActor.assumeIsolated {
                    box.handler()
                }
                return noErr
            },
            1,
            &eventSpec,
            retained,
            &handlerRef
        )
        carbonStorage.eventHandlerRef = handlerRef

        guard status == noErr else {
            carbonStorage.clear()
            return
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x54444354), id: 1) // 'TDCT'
        var hkRef: EventHotKeyRef?
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hkRef)
        carbonStorage.hotKeyRef = hkRef
    }
}
