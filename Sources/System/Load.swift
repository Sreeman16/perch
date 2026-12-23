import SwiftUI

@MainActor
final class Load: ObservableObject {
    @Published private(set) var cpu: Double = 0
    @Published private(set) var memory: Double = 0
    @Published private(set) var gpu: Double?
    @Published private(set) var history: [Double] = []
    private var last: (busy: UInt64, all: UInt64)?
    private var timer: Timer?

    /// Only measures while someone is looking.
    private var watchers: Set<String> = []
    func watch(_ on: Bool, by who: String = "home") {
        if on { watchers.insert(who) } else { watchers.remove(who) }
        timer?.invalidate()
        timer = nil
        guard !watchers.isEmpty else { return }
        read()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.read() } }
    }
    /// A single reading for background checks, without redrawing anything.
    func sample() { if timer == nil { read() } }
    func read() {
        var c = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        if withUnsafeMutablePointer(
            to: &c, { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) } })
            == KERN_SUCCESS
        {
            let t = c.cpu_ticks
            let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
            let all = busy + UInt64(t.2)
            if let l = last, all > l.all, busy >= l.busy { cpu = Double(busy - l.busy) / Double(all - l.all) }
            last = (busy, all)
        }
        var v = vm_statistics64()
        var m = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        if withUnsafeMutablePointer(
            to: &v, { $0.withMemoryRebound(to: integer_t.self, capacity: Int(m)) { host_statistics64(host, HOST_VM_INFO64, $0, &m) } })
            == KERN_SUCCESS
        {
            let used =
                UInt64(v.internal_page_count) - min(UInt64(v.purgeable_count), UInt64(v.internal_page_count)) + UInt64(v.wire_count)
                + UInt64(v.compressor_page_count)
            memory = min(1, Double(used) * Double(vm_kernel_page_size) / Double(ProcessInfo.processInfo.physicalMemory))
        }
        mach_port_deallocate(mach_task_self_, host)
        gpu = Self.graphics()
        history = (history + [cpu]).suffix(40)
    }
    private static func graphics() -> Double? {
        var it = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Double?
        while case let s = IOIteratorNext(it), s != 0 {
            if let d = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                as? [String: Any],
                let v = (d["Device Utilization %"] as? NSNumber)?.doubleValue
            {
                best = max(best ?? 0, v / 100)
            }
            IOObjectRelease(s)
        }
        return best
    }
}
