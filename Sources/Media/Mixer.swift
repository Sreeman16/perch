import Combine
import CoreAudio
import SwiftUI

/// A volume for each app that plays sound. An app at full volume is left alone; turning it down sends its sound through Perch.
/// Needs System Audio Recording, and macOS 14.4 or later.
@MainActor
final class Mixer: ObservableObject {
    static let shared = Mixer()
    struct App: Identifiable, Equatable {
        let id: String, name: String, path: String
        var processes: [AudioObjectID]
        var playing: Bool
    }
    @Published private(set) var apps: [App] = []
    @Published private(set) var levels: [String: Float] = [:]
    @Published private(set) var problem: String?
    private var taps: [String: AnyObject] = [:]

    static var supported: Bool {
        if #available(macOS 14.4, *) { return true }
        return false
    }

    // MARK: permission

    /// macOS has no public way to ask first, and without permission a turned-down app would simply go silent.
    private static func tcc<T>(_ n: String, _ t: T.Type) -> T? {
        guard let h = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW), let s = dlsym(h, n) else { return nil }
        return unsafeBitCast(s, to: t)
    }
    static var allowed: Bool {
        (tcc("TCCAccessPreflight", (@convention(c) (CFString, CFDictionary?) -> Int32).self)?("kTCCServiceAudioCapture" as CFString, nil)
            ?? 1) == 0
    }
    static func ask(_ done: @escaping @MainActor (Bool) -> Void) {
        typealias F = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let f = tcc("TCCAccessRequest", F.self) else { return done(false) }
        f("kTCCServiceAudioCapture" as CFString, nil) { ok in DispatchQueue.main.async { MainActor.assumeIsolated { done(ok) } } }
    }

    // MARK: who is playing

    private static func list(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(o, &a, 0, nil, &n) == noErr, n > 0 else { return [] }
        var v = [AudioObjectID](repeating: 0, count: Int(n) / 4)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? Array(v.prefix(Int(n) / 4)) : []
    }
    private static func number(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var n: UInt32 = 4
        var v: UInt32 = 0
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? v : 0
    }
    /// Browsers play sound from helper programs inside their own bundle, so the outermost app is the one to show.
    nonisolated static func owner(of path: String) -> String? {
        let p = path.components(separatedBy: "/")
        guard let i = p.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return p[...i].joined(separator: "/")
    }
    func refresh() {
        guard Self.supported else { return }
        var found: [String: App] = [:]
        for o in Self.list(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) {
            let pid = pid_t(bitPattern: Self.number(o, kAudioProcessPropertyPID))
            var b = [CChar](repeating: 0, count: 4096)
            guard pid > 0, pid != getpid(), proc_pidpath(pid, &b, 4096) > 0, let app = Self.owner(of: String(cString: b)) else { continue }
            let on = Self.number(o, kAudioProcessPropertyIsRunningOutput) != 0
            found[
                app,
                default: App(
                    id: app, name: FileManager.default.displayName(atPath: app).replacingOccurrences(of: ".app", with: ""), path: app,
                    processes: [], playing: false)
            ].processes.append(o)
            if on { found[app]?.playing = true }
        }
        let now = found.values.filter { $0.playing || levels[$0.id] != nil }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        for a in now where levels[a.id] != nil && apps.first(where: { $0.id == a.id })?.processes != a.processes { rebuild(a) }  // a new tab or window started playing
        for k in Array(taps.keys) where found[k] == nil { taps[k] = nil }  // the app quit
        if now != apps { apps = now }
    }

    // MARK: changing it

    func level(_ a: App) -> Float { levels[a.id] ?? 1 }
    func set(_ v: Float, for a: App) {
        guard Self.allowed else {
            Self.ask { [weak self] ok in
                self?.problem = ok ? nil : "Allow System Audio Recording for \(appName) in System Settings"
                if ok { self?.set(v, for: a) }
            }
            return
        }
        problem = nil
        if v >= 0.995 {
            levels[a.id] = nil
            taps[a.id] = nil
            return
        }
        levels[a.id] = max(0, v)
        if #available(macOS 14.4, *) { if let t = taps[a.id] as? Tap { t.level = max(0, v) } else { rebuild(a) } }
    }
    private func rebuild(_ a: App) {
        guard #available(macOS 14.4, *), let v = levels[a.id] else { return }
        taps[a.id] = nil
        guard let t = Tap(a.processes, level: v) else {
            levels[a.id] = nil
            problem = "\(a.name) can’t be adjusted right now"
            return
        }
        taps[a.id] = t
    }
    /// The sound now goes somewhere else, so the taps have to follow.
    func outputChanged() {
        taps = [:]
        for a in apps where levels[a.id] != nil { rebuild(a) }
    }
    func stop() { taps = [:] }

    /// Copies sound across, turned down. Handles one buffer with every channel in it as well as one buffer per channel.
    nonisolated static func mix(_ i: UnsafeMutableAudioBufferListPointer, _ o: UnsafeMutableAudioBufferListPointer, _ gain: Float) {
        for b in o { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        // An output device with a microphone puts it first; the tapped sound is always last.
        guard let s = i.last, let src = s.mData?.assumingMemoryBound(to: Float.self), s.mNumberChannels > 0 else { return }
        let sc = Int(s.mNumberChannels)
        let frames = Int(s.mDataByteSize) / 4 / sc
        var channel = 0
        for b in o {
            let bc = Int(b.mNumberChannels)
            guard bc > 0, let dst = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = min(frames, Int(b.mDataByteSize) / 4 / bc)
            for c in 0..<bc where channel + c < 2 {
                let from = min(channel + c, sc - 1)
                for f in 0..<n { dst[f * bc + c] = src[f * sc + from] * gain }
            }
            channel += bc
        }
    }
}

/// One app's sound: muted at the source, then played again at the chosen level.
@available(macOS 14.4, *)
private final class Tap {
    private var tap = AudioObjectID(0), device = AudioObjectID(0), proc: AudioDeviceIOProcID?
    private let gain = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    var level: Float { didSet { gain.pointee = level * level } }  // squared, so the slider feels even

    init?(_ processes: [AudioObjectID], level: Float) {
        self.level = level
        gain.initialize(to: level * level)
        let d = CATapDescription(stereoMixdownOfProcesses: processes)
        d.uuid = UUID()
        d.muteBehavior = .mutedWhenTapped
        d.isPrivate = true
        d.name = appName
        guard AudioHardwareCreateProcessTap(d, &tap) == noErr, let out = Self.outputUID() else {
            close()
            return nil
        }
        let spec: [String: Any] = [
            kAudioAggregateDeviceNameKey: appName, kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: out,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: out]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: d.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(spec as CFDictionary, &device) == noErr else {
            close()
            return nil
        }
        let g = gain
        guard
            AudioDeviceCreateIOProcIDWithBlock(
                &proc, device, nil,
                { _, input, _, output, _ in
                    Mixer.mix(
                        UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),
                        UnsafeMutableAudioBufferListPointer(output), g.pointee)
                }) == noErr, AudioDeviceStart(device, proc) == noErr
        else {
            close()
            return nil
        }
    }
    private static func outputUID() -> String? {
        var a = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var d = AudioObjectID(0)
        var n: UInt32 = 4
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &d) == noErr else { return nil }
        a.mSelector = kAudioDevicePropertyDeviceUID
        var s: Unmanaged<CFString>?
        n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &s) == noErr ? s?.takeRetainedValue() as String? : nil
    }
    private func close() {
        if device != 0 {
            AudioDeviceStop(device, proc)
            if let p = proc { AudioDeviceDestroyIOProcID(device, p) }
            AudioHardwareDestroyAggregateDevice(device)
            device = 0
            proc = nil
        }
        if tap != 0 {
            AudioHardwareDestroyProcessTap(tap)
            tap = 0
        }
    }
    deinit {
        close()
        gain.deallocate()
    }
}

struct MixerTab: View {
    @ObservedObject private var mixer = Mixer.shared
    private let tick = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
    var body: some View {
        Group {
            if !Mixer.supported {
                Empty(symbol: "slider.horizontal.3", title: "Needs macOS 14.4 or later")
            } else if mixer.apps.isEmpty {
                Empty(
                    symbol: "slider.horizontal.3", title: "Nothing is playing",
                    detail: "Apps show here while they make sound, each with its own volume.")
            } else {
                VStack(spacing: 8) {
                    Rows {
                        ForEach(mixer.apps) { a in
                            Row(height: 48) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: a.path)).resizable().frame(width: 26, height: 26)
                                Text(a.name).lineLimit(1).frame(width: 150, alignment: .leading)
                                Track(value: Double(mixer.level(a))) { v, _ in mixer.set(Float(v), for: a) }.accessibilityLabel(
                                    "\(a.name) volume")
                                Text("\(Int((mixer.level(a) * 100).rounded()))").monospacedDigit().foregroundStyle(Look.dim).frame(
                                    width: 30, alignment: .trailing)
                            }
                        }
                    }
                    if let p = mixer.problem {
                        HStack {
                            Text(p).font(.system(size: 12)).foregroundStyle(Look.dim)
                            Spacer()
                            Pill("Open Settings") { Access.open("AudioCapture") }
                        }
                    }
                }
            }
        }
        .onAppear { mixer.refresh() }.onReceive(tick) { _ in mixer.refresh() }
    }
}
