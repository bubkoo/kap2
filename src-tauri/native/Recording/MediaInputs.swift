import AVFoundation
import CoreAudio
import CoreMediaIO

@MainActor
enum MediaInputs {
    private static let cameraDiscovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified)
    private static let microphoneDiscovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
    private static var deviceDiscovery: AVCaptureDevice.DiscoverySession?

    static var cameras: [AVCaptureDevice] {
        let screenIDs = Set(usbDevices.map(\.uniqueID))
        return cameraDiscovery.devices.filter { $0.isConnected && !screenIDs.contains($0.uniqueID) }
    }

    static var microphones: [AVCaptureDevice] { microphoneDiscovery.devices.filter(\.isConnected) }

    static func screenMicrophoneID(preferred: String?, availableIDs: [String] = microphones.map(\.uniqueID),
                                   systemDefaultID: String? = AVCaptureDevice.default(for: .audio)?.uniqueID) throws -> String {
        if let preferred, availableIDs.contains(preferred) { return preferred }
        guard let systemDefaultID else { throw MediaCaptureError.microphoneUnavailable }
        return systemDefaultID
    }

    static var usbDevices: [AVCaptureDevice] {
        // Wired iOS screen inputs are external, muxed video and audio capture devices.
        let discovery = deviceDiscovery ?? AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .muxed, position: .unspecified)
        return discovery.devices.filter { device in
            let transport = UInt32(bitPattern: device.transportType)
            return device.isConnected && !device.isContinuityCamera && device.manufacturer == "Apple Inc."
                && transport != kAudioDeviceTransportTypeContinuityCaptureWireless
                && transport != kAudioDeviceTransportTypeAirPlay
        }
    }

    static func enableUSBDevices() -> Bool {
        if deviceDiscovery != nil { return true }
        // These switches control which capture devices are presented to this process.
        _ = setScreenDeviceVisibility(kCMIOHardwarePropertyAllowWirelessScreenCaptureDevices, enabled: false)
        guard setScreenDeviceVisibility(kCMIOHardwarePropertyAllowScreenCaptureDevices, enabled: true) else { return false }
        deviceDiscovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified)
        return true
    }

    private static func setScreenDeviceVisibility(_ selector: Int, enabled: Bool) -> Bool {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        let size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = enabled ? 1 : 0
        if CMIOObjectSetPropertyData(system, &address, 0, nil, size, &value) == noErr { return true }
        var current: UInt32 = 0
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &current) == noErr
            && used == size && current == value
    }
}
