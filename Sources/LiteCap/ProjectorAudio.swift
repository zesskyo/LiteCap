import AVFoundation
import CoreAudio
import LiteCapCore

/// An audio output device (speakers, headphones, BlackHole, …).
struct OutputDevice: Identifiable, Hashable {
    let id: String // Core Audio device UID (stable across restarts)
    let name: String
    let deviceID: AudioDeviceID
}

enum AudioDevices {
    /// Every device that can play sound.
    static func outputs() -> [OutputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioObjectPropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? "Output"
            guard !name.hasPrefix("LiteCap") else { return nil } // our own private capture devices
            return OutputDevice(id: uid, name: name, deviceID: id)
        }
    }

    /// BlackHole (or another virtual device) if installed: a silent output only other apps hear.
    static func defaultProjectorOutput(_ devices: [OutputDevice]) -> OutputDevice? {
        devices.first { $0.name.localizedCaseInsensitiveContains("BlackHole") }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// Plays one of the 6 tracks to a chosen output device while the Projector is open,
/// so a Discord/Zoom share of the Projector can carry LiteCap's mix.
final class ProjectorAudio: @unchecked Sendable {
    /// Filled by the mixer (AudioEngine) with the chosen track's audio.
    let ring = AudioRing()
    private var engine: AVAudioEngine?
    private(set) var deviceUID: String?

    var isRunning: Bool { engine != nil }

    func start(on device: OutputDevice) throws {
        if deviceUID == device.id, engine != nil { return }
        stop()
        let engine = AVAudioEngine()
        try engine.outputNode.auAudioUnit.setDeviceID(device.deviceID)
        let ring = self.ring
        let source = AVAudioSourceNode(format: mixFormat) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            ring.read(left: left, right: right, frames: Int(frameCount))
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: mixFormat)
        engine.prepare()
        try engine.start()
        self.engine = engine
        deviceUID = device.id
    }

    func stop() {
        engine?.stop()
        engine = nil
        deviceUID = nil
        ring.reset()
    }
}
