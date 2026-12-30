import CoreAudio
import Foundation

/// Represents an available macOS audio input device discovered via CoreAudio.
public struct MicrophoneDevice: Equatable, Hashable, Sendable, Identifiable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let isBuiltIn: Bool
    public let isBluetooth: Bool
    public let isSystemDefault: Bool

    public init(
        id: AudioDeviceID,
        uid: String,
        name: String,
        isBuiltIn: Bool,
        isBluetooth: Bool,
        isSystemDefault: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isBluetooth = isBluetooth
        self.isSystemDefault = isSystemDefault
    }
}

/// Enumerates macOS input microphones and resolves the best capture device,
/// preferring the built-in Mac microphone over Bluetooth headsets (AirPods HFP) when configured.
public enum MicrophoneCatalog {
    /// Lists all active CoreAudio input devices on this Mac.
    public static func availableInputs() -> [MicrophoneDevice] {
        let defaultID = systemDefaultInputDeviceID()
        let deviceIDs = allAudioDeviceIDs()

        var inputs: [MicrophoneDevice] = []
        for devID in deviceIDs where hasInputStreams(devID) {
            guard let uid = stringProperty(devID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(devID, selector: kAudioDevicePropertyDeviceNameCFString) else {
                continue
            }
            let transport = uint32Property(devID, selector: kAudioDevicePropertyTransportType) ?? 0
            let isBuiltIn = (transport == kAudioDeviceTransportTypeBuiltIn)
            let isBluetooth = (transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)
            inputs.append(MicrophoneDevice(
                id: devID,
                uid: uid,
                name: name,
                isBuiltIn: isBuiltIn,
                isBluetooth: isBluetooth,
                isSystemDefault: devID == defaultID
            ))
        }

        return inputs.sorted { a, b in
            if a.isBuiltIn != b.isBuiltIn { return a.isBuiltIn }
            if a.isSystemDefault != b.isSystemDefault { return a.isSystemDefault }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Pure device-selection rule:
    /// 1. Explicit user selection (`preferredUID`) if currently connected.
    /// 2. In automatic mode (`preferredUID == nil`): if the system default is Bluetooth and `avoidBluetooth` is `true`,
    ///    pick the built-in microphone so AirPods stay in high-quality stereo A2DP and recognition stays crisp.
    /// 3. Otherwise use the system default (or first available input).
    public static func selectDevice(
        from devices: [MicrophoneDevice],
        preferredUID: String?,
        avoidBluetooth: Bool
    ) -> MicrophoneDevice? {
        if let uid = preferredUID, !uid.isEmpty,
           let match = devices.first(where: { $0.uid == uid }) {
            return match
        }

        let sysDefault = devices.first(where: { $0.isSystemDefault })
        if avoidBluetooth, let sysDefault, sysDefault.isBluetooth {
            if let builtIn = devices.first(where: { $0.isBuiltIn }) {
                return builtIn
            }
        }

        return sysDefault ?? devices.first(where: { $0.isBuiltIn }) ?? devices.first
    }

    /// Convenience resolving the live `AudioDeviceID` to pass to `AudioCaptureEngine`.
    /// Returns `nil` when the system default should be used directly without explicit overriding.
    public static func resolvePreferredDeviceID(preferredUID: String?, avoidBluetooth: Bool) -> AudioDeviceID? {
        let inputs = availableInputs()
        guard let chosen = selectDevice(from: inputs, preferredUID: preferredUID, avoidBluetooth: avoidBluetooth) else {
            return nil
        }
        return chosen.isSystemDefault ? nil : chosen.id
    }

    // MARK: - CoreAudio Property Helpers

    private static func systemDefaultInputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devID)
        return status == noErr ? devID : 0
    }

    private static func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static func hasInputStreams(_ devID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(devID, &address, 0, nil, &size) == noErr else {
            return false
        }
        return size > 0
    }

    private static func uint32Property(_ devID: AudioDeviceID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(devID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func stringProperty(_ devID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(devID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = value?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }
}
