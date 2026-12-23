import CoreMediaIO
import IOKit
import SwiftUI

struct DevicesTab: View {
    @ObservedObject private var d = Hub.shared.devices
    @ObservedObject private var b = Hub.shared.battery
    var body: some View {
        Rows {
            if let p = b.percent {
                Row {
                    Image(systemName: "laptopcomputer").frame(width: 22)
                    Text("This Mac")
                    Text([d.health.map { "\($0)% health" }, d.cycles.map { "\($0) cycles" }].compactMap { $0 }.joined(separator: ", "))
                        .font(.system(size: 12)).foregroundStyle(Look.dim)
                    Spacer()
                    level(p, b.charging)
                }
            }
            ForEach(d.list) { x in
                Row {
                    Image(systemName: x.symbol).frame(width: 22)
                    Text(x.name).lineLimit(1)
                    Spacer()
                    level(x.level, false)
                }
            }
            ForEach(d.drives) { v in
                Row {
                    Image(systemName: "externaldrive.fill").frame(width: 22)
                    Text(v.name).lineLimit(1)
                    Text(v.free).font(.system(size: 12)).foregroundStyle(Look.dim)
                    Spacer()
                    Pill("Eject") { d.eject(v) }
                }
            }
        }
        .onAppear { d.refresh() }
    }
    private func level(_ p: Int, _ charging: Bool) -> some View {
        HStack(spacing: 5) {
            if charging { Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundStyle(.green) }
            Text("\(p)%").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(
                p <= 20 && !charging ? Look.accent : .white)
        }
    }
}

@MainActor
final class Devices: ObservableObject {
    struct Device: Identifiable, Equatable { let id: String, name: String, level: Int, symbol: String }
    struct Drive: Identifiable, Equatable { let id: URL, name: String, free: String }
    @Published private(set) var list: [Device] = []
    @Published private(set) var drives: [Drive] = []
    @Published private(set) var cycles: Int?
    @Published private(set) var health: Int?
    func refresh() {
        let k: [URLResourceKey] = [
            .volumeIsEjectableKey, .volumeIsInternalKey, .volumeLocalizedNameKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        drives = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: k, options: .skipHiddenVolumes) ?? []).compactMap {
            u in
            guard u.path != "/", let v = try? u.resourceValues(forKeys: Set(k)), v.volumeIsInternal != true || v.volumeIsEjectable == true
            else { return nil }
            return Drive(
                id: u, name: v.volumeLocalizedName ?? u.lastPathComponent,
                free: ByteCountFormatter.string(fromByteCount: Int64(v.volumeAvailableCapacity ?? 0), countStyle: .file) + " free")
        }
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if s != 0 {
            let more = IORegistryEntryCreateCFProperty(s, "BatteryData" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any] ?? [:]
            func n(_ k: String) -> Int? {
                ((IORegistryEntryCreateCFProperty(s, k as CFString, nil, 0)?.takeRetainedValue() ?? more[k] as AnyObject?) as? NSNumber)?
                    .intValue
            }
            cycles = n("CycleCount")
            if let d = n("DesignCapacity"), d > 0, let m = n("AppleRawMaxCapacity") ?? n("NominalChargeCapacity") {
                health = min(100, Int((Double(m) / Double(d) * 100).rounded()))
            }
            IOObjectRelease(s)
        }
        Task { @MainActor in
            let r = await Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
            list = Self.parse(Data(r.out.utf8))
        }
    }
    nonisolated static func parse(_ d: Data) -> [Device] {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
            let top = (j["SPBluetoothDataType"] as? [[String: Any]])?.first
        else { return [] }
        var out: [Device] = []
        for x in top["device_connected"] as? [[String: Any]] ?? [] {
            for (name, v) in x {
                guard let i = v as? [String: Any] else { continue }
                let kind = (i["device_minorType"] as? String ?? "").lowercased()
                let sym =
                    name.localizedCaseInsensitiveContains("airpods")
                    ? "airpods"
                    : kind.contains("mouse")
                        ? "computermouse.fill"
                        : kind.contains("keyboard")
                            ? "keyboard.fill"
                            : kind.contains("trackpad")
                                ? "rectangle.and.hand.point.up.left.fill"
                                : kind.contains("head") ? "headphones" : "dot.radiowaves.left.and.right"
                for (key, part) in [
                    ("device_batteryLevelMain", ""), ("device_batteryLevelLeft", " left"), ("device_batteryLevelRight", " right"),
                    ("device_batteryLevelCase", " case"),
                ] {
                    if let t = i[key] as? String, let n = Int(t.filter(\.isNumber)) {
                        out.append(Device(id: name + part, name: name + part, level: n, symbol: sym))
                    }
                }
            }
        }
        return out.sorted { $0.name < $1.name }
    }
    func eject(_ d: Drive) {
        Task { @MainActor in
            let u = d.id
            let e: Error? = await Task.detached {
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: u)
                    return nil
                } catch { return error }
            }.value
            Islands.shared.show(
                e == nil
                    ? Toast(symbol: "eject.fill", title: "\(d.name) can be unplugged", color: .green)
                    : Toast(
                        symbol: "exclamationmark.triangle.fill", title: "\(d.name) is still in use",
                        detail: "Close its files and try again", color: .orange), for: 4)
            refresh()
        }
    }
}
