@preconcurrency import AVFoundation
import CoreAudio

/// A microphone the user can choose.
struct AudioInput: Identifiable, Hashable, Sendable {
    /// Stays the same when the device is unplugged and connected again.
    let id: String
    let name: String

    static func all() -> [AudioInput] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { AudioInput(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// The number macOS uses for a connected device now, or nil when it isn't connected.
    static func deviceID(for id: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var uid = id as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}
