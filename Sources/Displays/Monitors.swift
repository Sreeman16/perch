import SwiftUI

/// Brightness of displays that aren't built in, over the control channel in their own cable (DDC).
@MainActor
final class Monitors: ObservableObject {
    static let shared = Monitors()
    /// 0 to 1, for displays that answered.
    @Published private(set) var level: [CGDirectDisplayID: Double] = [:]
    private let line = DispatchQueue(label: "perch.monitors", qos: .userInitiated)
    private var wires: [CGDirectDisplayID: Wire] = [:], waiting: [CGDirectDisplayID: Double] = [:], busy = false

    struct Wire: @unchecked Sendable {
        let service: CFTypeRef
        var top = 100
        private typealias IO = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
        private static func f<T>(_ n: String, _ t: T.Type) -> T? {
            guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW), let s = dlsym(h, n) else { return nil }
            return unsafeBitCast(s, to: t)
        }
        static func open(_ s: io_service_t) -> Wire? {
            f("IOAVServiceCreateWithService", (@convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?).self)?(nil, s).map {
                Wire(service: $0.takeRetainedValue())
            }
        }
        private func send(_ d: [UInt8]) -> Bool {
            var p = Monitors.packet(d)
            return Self.f("IOAVServiceWriteI2C", IO.self)?(service, 0x37, 0x51, &p, UInt32(p.count)) == 0
        }
        func read() -> (now: Int, top: Int)? {
            for _ in 0..<4 {
                if send([0x10]) {
                    usleep(50_000)
                    var r = [UInt8](repeating: 0, count: 11)
                    if Self.f("IOAVServiceReadI2C", IO.self)?(service, 0x37, 0x51, &r, 11) == 0, let v = Monitors.reply(r) { return v }
                }
                usleep(50_000)
            }
            return nil
        }
        func write(_ v: Int) -> Bool {
            let ok = send([0x10, UInt8(v >> 8), UInt8(v & 255)])
            usleep(50_000)
            return ok
        }
    }
    /// The display's own wire format: length, data, then every byte combined as a check.
    nonisolated static func packet(_ d: [UInt8]) -> [UInt8] {
        let p = [UInt8(0x80 | (d.count + 1)), UInt8(d.count)] + d
        return p + [p.reduce(d.count == 1 ? 0x6E : 0x6E ^ 0x51, ^)]
    }
    nonisolated static func reply(_ r: [UInt8]) -> (now: Int, top: Int)? {
        guard r.count == 11, r[2] == 2, r[3] == 0, r[4] == 0x10, r.dropLast().reduce(0x50, ^) == r[10] else { return nil }
        let top = Int(r[6]) << 8 | Int(r[7])
        let now = Int(r[8]) << 8 | Int(r[9])
        return top > 0 ? (min(now, top), top) : nil
    }

    /// Which control channel belongs to which display: the registry lists each display's picture hardware just before its channel.
    nonisolated private static func find(_ ids: [CGDirectDisplayID]) -> [CGDirectDisplayID: Wire] {
        typealias Info = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
        let info = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_NOW).flatMap {
            dlsym($0, "CoreDisplay_DisplayCreateInfoDictionary")
        }.map { unsafeBitCast($0, to: Info.self) }
        let place = Dictionary(
            ids.compactMap { id in ((info?(id)?.takeRetainedValue() as NSDictionary?)?["IODisplayLocation"] as? String).map { ($0, id) } },
            uniquingKeysWith: { a, _ in a })
        var it: io_iterator_t = 0
        var path = ""
        var out: [CGDirectDisplayID: Wire] = [:]
        var all: [Wire] = []
        guard
            IORegistryEntryCreateIterator(
                IORegistryGetRootEntry(kIOMainPortDefault), kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it)
                == KERN_SUCCESS
        else { return [:] }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            var n = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(s, &n)
            let c = String(cString: n)
            if c == "AppleCLCD2" || c == "IOMobileFramebufferShim" {
                var p = [CChar](repeating: 0, count: 1024)
                IORegistryEntryGetPath(s, kIOServicePlane, &p)
                path = String(cString: p)
            } else if c == "DCPAVServiceProxy",
                IORegistryEntryCreateCFProperty(s, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String == "External",
                let w = Wire.open(s)
            {
                all.append(w)
                if let id = place[path] { out[id] = w }
            }
        }
        if out.isEmpty, all.count == 1, ids.count == 1 { out[ids[0]] = all[0] }  // only one it could be
        return out
    }
    func update(_ done: @escaping @MainActor () -> Void = {}) {
        let ids = Tone.displays().filter { !$0.builtIn }.map(\.id)
        guard !ids.isEmpty else {
            level = [:]
            wires = [:]
            return done()
        }
        line.async {
            var w: [CGDirectDisplayID: Wire] = [:]
            var l: [CGDirectDisplayID: Double] = [:]
            for (id, x) in Self.find(ids) {
                if let v = x.read() {
                    var y = x
                    y.top = v.top
                    w[id] = y
                    l[id] = Double(v.now) / Double(v.top)
                }
            }
            let a = w
            let b = l
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.wires = a
                    if !self.busy { self.level = b }
                    done()
                }
            }
        }
    }
    /// Displays answer slowly, so while one change is on its way only the newest of the rest is kept.
    func set(_ v: Double, _ id: CGDirectDisplayID) {
        guard wires[id] != nil else { return }
        let v = min(max(v, 0), 1)
        level[id] = v
        waiting[id] = v
        next()
    }
    private func next() {
        guard !busy, let (id, v) = waiting.first, let w = wires[id] else { return }
        busy = true
        waiting[id] = nil
        line.async {
            _ = w.write(Int((v * Double(w.top)).rounded()))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    self.next()
                }
            }
        }
    }
    /// What the display itself says now.
    func ask(_ id: CGDirectDisplayID) async -> Double? {
        guard let w = wires[id] else { return nil }
        return await withCheckedContinuation { c in line.async { c.resume(returning: w.read().map { Double($0.now) / Double($0.top) }) } }
    }

    /// Changes the display under the pointer, or the built-in one, and says so there.
    static func nudge(_ d: Float) -> Float? {
        let at = NSEvent.mouseLocation
        let id =
            (NSScreen.screens.first { NSMouseInRect(at, $0.frame, false) }?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
            as? NSNumber)?.uint32Value
        var v: Float
        if let id, let l = shared.level[id] {
            v = min(max(Float(l) + d, 0), 1)
            if d != 0 { shared.set(Double(v), id) }
        } else if let b = Switches.builtIn, let l = Switches.brightness(b) {
            v = min(max(l + d, 0), 1)
            if d != 0 { Switches.setBrightness(v, b) }
        } else {
            return nil
        }
        if d != 0 {
            Islands.shared.show(Toast(symbol: v < 0.5 ? "sun.min.fill" : "sun.max.fill", title: "Brightness", level: Double(v)), for: 1.4)
        }
        return v
    }
}
