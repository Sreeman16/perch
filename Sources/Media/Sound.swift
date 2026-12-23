import CoreAudio
import Foundation

/// The Mac's output volume and microphone.
@MainActor
final class Sound: ObservableObject {
    @Published private(set) var volume: Float = 0
    @Published private(set) var muted = false
    @Published private(set) var micMuted = false
    @Published private(set) var output = ""
    struct Output: Identifiable, Equatable { let id: AudioDeviceID, name: String }
    @Published private(set) var outputs: [Output] = []
    var onVolume: () -> Void = {}
    var onOutput: (String) -> Void = { _ in }

    private var device = AudioDeviceID(0)
    private lazy var changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.read(tell: true) } }

    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static let mainVolume = AudioObjectPropertySelector(0x766D7663)  // 'vmvc', what the volume keys change
    private static func get<T: BitwiseCopyable>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ start: T) -> T? {
        var a = a
        var v = start
        var n = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(id, &a) else { return nil }
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }
    @discardableResult
    private static func set<T: BitwiseCopyable>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> Bool {
        var a = a
        var v = v
        var ok = DarwinBoolean(false)
        guard AudioObjectHasProperty(id, &a), AudioObjectIsPropertySettable(id, &a, &ok) == noErr, ok.boolValue else { return false }
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v) == noErr
    }
    private static func current(_ s: AudioObjectPropertySelector) -> AudioDeviceID {
        get(AudioObjectID(kAudioObjectSystemObject), address(s), AudioDeviceID(0)) ?? 0
    }
    private static func name(_ id: AudioDeviceID) -> String {
        get(id, address(kAudioObjectPropertyName), Unmanaged<CFString>?.none)??.takeRetainedValue() as String? ?? "Speakers"
    }

    func start() {
        var a = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attach(tell: true) }
        }
        attach(tell: false)
        readMic()
    }

    private var watched: [AudioObjectPropertyAddress] {
        [
            Self.address(Self.mainVolume, kAudioDevicePropertyScopeOutput),
            Self.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput),
        ]
    }

    private func attach(tell: Bool) {
        for var a in watched where device != 0 { AudioObjectRemovePropertyListenerBlock(device, &a, .main, changed) }
        let before = output
        device = Self.current(kAudioHardwarePropertyDefaultOutputDevice)
        output = Self.name(device)
        for var a in watched { AudioObjectAddPropertyListenerBlock(device, &a, .main, changed) }
        read(tell: false)
        if tell, output != before { onOutput(output) }
    }

    private func read(tell: Bool) {
        let v = Self.get(device, watched[0], Float32(0)) ?? 0
        let m = (Self.get(device, watched[1], UInt32(0)) ?? 0) != 0
        guard abs(v - volume) > 0.001 || m != muted else { return }
        volume = v
        muted = m
        if tell { onVolume() }
    }

    /// Some displays and HDMI outputs have no volume of their own.
    var adjustable: Bool {
        var a = watched[0]
        var ok = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(device, &a, &ok) == noErr && ok.boolValue
    }
    func toggleMute() {
        Self.set(device, watched[1], UInt32(muted ? 0 : 1))
        read(tell: false)
    }
    /// Shows the level even when it is already at the end and nothing changed.
    func announce() {
        read(tell: false)
        onVolume()
    }
    func listOutputs() {
        var a = Self.address(kAudioHardwarePropertyDevices)
        var n: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &n) == noErr else { return }
        var ids = [AudioDeviceID](repeating: 0, count: Int(n) / 4)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &n, &ids) == noErr else { return }
        outputs = ids.filter { d in
            var s = Self.address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var z: UInt32 = 0
            return AudioObjectGetPropertyDataSize(d, &s, 0, nil, &z) == noErr && z > 0
                && (Self.get(d, Self.address(kAudioDevicePropertyIsHidden), UInt32(0)) ?? 0) == 0
        }
        .map { Output(id: $0, name: Self.name($0)) }
    }
    func use(_ o: Output) {
        Self.set(AudioObjectID(kAudioObjectSystemObject), Self.address(kAudioHardwarePropertyDefaultOutputDevice), o.id)
    }
    func setVolume(_ v: Float) {
        Self.set(device, watched[0], Float32(min(max(v, 0), 1)))
        if muted { Self.set(device, watched[1], UInt32(0)) }
    }

    private var mic: (AudioDeviceID, AudioObjectPropertyAddress) {
        (Self.current(kAudioHardwarePropertyDefaultInputDevice), Self.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput))
    }
    func readMic() { micMuted = (Self.get(mic.0, mic.1, UInt32(0)) ?? 0) != 0 }
    /// False if this microphone has no mute switch.
    func toggleMic() -> Bool {
        readMic()
        let ok = Self.set(mic.0, mic.1, UInt32(micMuted ? 0 : 1))
        readMic()
        return ok
    }
}
