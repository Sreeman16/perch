import Carbon.HIToolbox
import IOKit.hid
import QuartzCore
import SwiftUI

/// Things a knock, a tapped key or a slide can do.
enum Deed: String, CaseIterable, Identifiable {
    case none, play, next, mic, screenshot, open, search, awake, dictate, lock
    var id: String { rawValue }
    var label: String {
        [
            "none": "Nothing", "play": "Play or pause", "next": "Next song", "mic": "Mute the microphone",
            "screenshot": "Take a screenshot", "open": "Open Perch", "search": "Search", "awake": "Keep the Mac awake",
            "dictate": "Dictate", "lock": "Lock the Mac",
        ][rawValue]!
    }
    @MainActor func run() {
        let h = Hub.shared
        switch self {
        case .none: break
        case .play: h.media.send(.toggle)
        case .next: h.media.send(.next)
        case .mic:
            if h.sound.toggleMic() {
                Islands.shared.show(
                    Toast(
                        symbol: h.sound.micMuted ? "mic.slash.fill" : "mic.fill",
                        title: h.sound.micMuted ? "Microphone is muted" : "Microphone is on"))
            }
        case .screenshot: Capture.shared.screenshot()
        case .open:
            if let i = Islands.shared.active {
                if i.island.mode == .open {
                    i.close(animated: true)
                } else {
                    i.open()
                    i.island.pinned = true
                }
            }
        case .search: Palette.shared.toggle()
        case .awake:
            h.awake.toggle()
            Islands.shared.show(
                Toast(
                    symbol: h.awake.on ? "cup.and.saucer.fill" : "cup.and.saucer", title: h.awake.on ? "Staying awake" : "Sleeps as usual"))
        case .dictate: Voice.shared.dictate()
        case .lock: Switches.lock()
        }
    }
}

/// Finds one, two or three short bumps in the motion sensor's readings. Longer shaking, such as carrying the Mac, doesn't count.
struct KnockFinder {
    let bar: Double
    private var rest: Double?, last = -10.0, count = 0, busySince: Double?, busyAt = -10.0, block = -10.0
    init(level: Int) { bar = [0.14, 0.07, 0.035][min(max(level, 0), 2)] }
    /// `g` is the strength of the reading and `quiet` is false right after a key or click. Returns a number once knocking has ended.
    mutating func add(_ g: Double, at t: Double, quiet: Bool) -> Int? {
        guard let r = rest else {
            rest = g
            return nil
        }
        let d = abs(g - r)
        rest = r + (g - r) * 0.02
        if !quiet {
            block = t + 0.35
            count = 0
        }
        if d > bar * 0.5 {
            if busySince == nil || t - busyAt > 0.03 { busySince = t }
            busyAt = t
            if t - busySince! > 0.12 {
                block = t + 0.6
                count = 0
            }
        }
        guard t > block else { return nil }
        if d > bar, t - last > 0.13 {
            count += 1
            last = t
            return nil
        }
        if count > 0, t - last > 0.5 {
            let n = count
            count = 0
            return n <= 3 ? n : nil
        }
        return nil
    }
}

/// Counts quick taps of one modifier key pressed on its own.
struct TapCount {
    private var down: Double?, last = -10.0, count = 0
    mutating func change(pressed: Bool, alone: Bool, at t: Double) {
        if pressed {
            down = alone ? t : nil
            if !alone { count = 0 }
        } else if let d = down {
            down = nil
            if t - d < 0.25 {
                count = t - last < 0.4 ? count + 1 : 1
                last = t
            } else {
                count = 0
            }
        }
    }
    mutating func other() {
        down = nil
        count = 0
    }
    mutating func done(at t: Double) -> Int? {
        guard count > 0, down == nil, t - last > 0.4 else { return nil }
        let n = count
        count = 0
        return n <= 3 ? n : nil
    }
}

@MainActor
final class Knock {
    static let shared = Knock()
    private var reader: Reader?
    var taps = TapCount(), tapTimer: Timer?

    /// Reads the built-in motion sensor on its own thread. Only this sensor is switched on, and it is switched off again.
    final class Reader: @unchecked Sendable {
        private let device: IOHIDDevice, driver: io_service_t, buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        private var loop: CFRunLoop?, finder: KnockFinder
        let found: @Sendable (Int) -> Void
        private(set) var readings = 0
        static func services(_ c: String) -> [io_service_t] {
            var it: io_iterator_t = 0
            var out: [io_service_t] = []
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(c), &it)
            while case let s = IOIteratorNext(it), s != 0 {
                if IORegistryEntryCreateCFProperty(s, "Product" as CFString, nil, 0)?.takeRetainedValue() as? String == "accel" {
                    out.append(s)
                } else {
                    IOObjectRelease(s)
                }
            }
            IOObjectRelease(it)
            return out
        }
        static var present: Bool {
            let s = services("AppleSPUHIDDevice")
            s.forEach { IOObjectRelease($0) }
            return !s.isEmpty
        }
        init?(level: Int, _ f: @escaping @Sendable (Int) -> Void) {
            guard let s = Self.services("AppleSPUHIDDevice").first, let d = IOHIDDeviceCreate(kCFAllocatorDefault, s),
                let r = Self.services("AppleSPUHIDDriver").first, IOHIDDeviceOpen(d, 0) == kIOReturnSuccess
            else { return nil }
            device = d
            driver = r
            finder = KnockFinder(level: level)
            found = f
        }
        private static func power(_ d: io_service_t, _ on: Bool) {
            for (k, v) in [
                ("SensorPropertyReportingState", on ? 1 : 0), ("SensorPropertyPowerState", on ? 1 : 0), ("ReportInterval", on ? 4000 : 0),
            ] { IORegistryEntrySetCFProperty(d, k as CFString, v as CFNumber) }
        }
        static func off() {
            for d in services("AppleSPUHIDDriver") {
                power(d, false)
                IOObjectRelease(d)
            }
        }
        func start() {
            let t = Thread { [self] in
                loop = CFRunLoopGetCurrent()
                IOHIDDeviceRegisterInputReportCallback(
                    device, buffer, 64,
                    { c, _, _, _, _, r, n in if n >= 18 { Unmanaged<Reader>.fromOpaque(c!).takeUnretainedValue().got(r) } },
                    Unmanaged.passUnretained(self).toOpaque())
                IOHIDDeviceScheduleWithRunLoop(device, loop!, CFRunLoopMode.defaultMode.rawValue)
                Self.power(driver, true)
                CFRunLoopRun()
                IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
                IOHIDDeviceClose(device, 0)
            }
            t.name = "perch.knock"
            t.start()
        }
        func stop() {
            Self.power(driver, false)
            if let l = loop { CFRunLoopStop(l) }
        }
        private func got(_ r: UnsafeMutablePointer<UInt8>) {
            readings += 1
            func v(_ o: Int) -> Double {
                Double(Int32(bitPattern: UInt32(r[o]) | UInt32(r[o + 1]) << 8 | UInt32(r[o + 2]) << 16 | UInt32(r[o + 3]) << 24)) / 65536
            }
            let x = v(6)
            let y = v(10)
            let z = v(14)
            let g = (x * x + y * y + z * z).squareRoot()
            let calm =
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 0.3
                && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) > 0.3
            if let n = finder.add(g, at: ProcessInfo.processInfo.systemUptime, quiet: calm) { found(n) }
        }
    }
    func update() {
        if reader != nil {
            reader?.stop()
            reader = nil
        } else if UserDefaults.standard.bool(forKey: "knockRunning") {
            Reader.off()
        }  // left on by a crash
        tapTimer?.invalidate()
        tapTimer = nil
        taps = TapCount()
        if Prefs.knock {
            reader = Reader(level: Prefs.knockLevel) { n in DispatchQueue.main.async { MainActor.assumeIsolated { Self.run(n) } } }
            reader?.start()
        }
        UserDefaults.standard.set(reader != nil, forKey: "knockRunning")
        if Prefs.knockKey != 0 {
            tapTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated { if let n = Knock.shared.taps.done(at: ProcessInfo.processInfo.systemUptime) { Self.run(n) } }
            }
            tapTimer?.tolerance = 0.05
        }
    }
    func stop() {
        reader?.stop()
        reader = nil
        UserDefaults.standard.set(false, forKey: "knockRunning")
    }
    static func run(_ n: Int) { Prefs.deed(n).run() }
    static let keys: [(name: String, code: Int, flag: CGEventFlags)] = [
        ("Off", 0, []), ("⌃ Control", kVK_Control, .maskControl), ("⌥ Option", kVK_Option, .maskAlternate),
        ("⌘ Command", kVK_Command, .maskCommand), ("⇧ Shift", kVK_Shift, .maskShift), ("Right ⌥", kVK_RightOption, .maskAlternate),
        ("Right ⌘", kVK_RightCommand, .maskCommand),
    ]
    func modifier(_ e: CGEvent) {
        let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
        guard let k = Self.keys.first(where: { $0.code == Prefs.knockKey }), k.code != 0 else { return }
        guard code == k.code else { return taps.other() }
        let f = e.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        taps.change(pressed: f.contains(k.flag), alone: f == k.flag, at: ProcessInfo.processInfo.systemUptime)
    }
}
