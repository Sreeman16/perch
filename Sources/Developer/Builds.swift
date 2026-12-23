import QuartzCore
import SwiftUI

/// Says how a build ended, from the record Xcode writes after each one.
@MainActor
final class Builds {
    static let shared = Builds()
    struct Result: Equatable { let id: String, name: String, status: String, errors: Int, warnings: Int, seconds: Double, ended: Double }
    private var timer: Timer?, seen: [String: Date] = [:], since = Date().timeIntervalSinceReferenceDate, began: Date?, announced = false
    static var folder: URL {
        let c = UserDefaults(suiteName: "com.apple.dt.Xcode")?.string(forKey: "IDECustomDerivedDataLocation")
        return c.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/Xcode/DerivedData")
    }
    nonisolated static func parse(_ d: Data) -> [Result] {
        guard let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
            let l = p["logs"] as? [String: [String: Any]]
        else { return [] }
        return l.compactMap { k, v in
            guard let o = v["primaryObservable"] as? [String: Any], let a = v["timeStartedRecording"] as? Double,
                let b = v["timeStoppedRecording"] as? Double
            else { return nil }
            return Result(
                id: k, name: v["schemeIdentifier-schemeName"] as? String ?? v["title"] as? String ?? "Xcode",
                status: o["highLevelStatus"] as? String ?? "", errors: o["totalNumberOfErrors"] as? Int ?? 0,
                warnings: o["totalNumberOfWarnings"] as? Int ?? 0, seconds: b - a, ended: b)
        }.sorted { $0.ended < $1.ended }
    }
    nonisolated static func toast(_ r: Result) -> Toast {
        func n(_ c: Int, _ w: String) -> String { "\(c) \(w)\(c == 1 ? "" : "s")" }
        let bad = r.errors > 0 || r.status == "E"
        let what = [
            r.errors > 0 ? n(r.errors, "error") : nil, r.warnings > 0 ? n(r.warnings, "warning") : nil,
            "\(max(1, Int(r.seconds.rounded()))) s",
        ].compactMap { $0 }.joined(separator: ", ")
        return Toast(
            symbol: bad ? "xmark.octagon.fill" : "hammer.fill", title: bad ? "\(r.name) didn’t build" : "\(r.name) is built", detail: what,
            color: bad ? .red : .green)
    }
    func update() {
        timer?.invalidate()
        timer = nil
        guard Prefs.showBuilds else { return }
        since = Date().timeIntervalSinceReferenceDate
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { Builds.shared.look() } }
        timer?.tolerance = 0.5
    }
    private func look() {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dt.Xcode").isEmpty else { return }
        check(Self.folder)
        // The build service has helpers of its own only while it is working.
        if Self.working() {
            if began == nil {
                began = Date()
                announced = false
            }
            if !announced, Date().timeIntervalSince(began!) > 6 {
                announced = true
                Islands.shared.show(Toast(symbol: "hammer.fill", title: "Xcode is building", detail: "You’ll hear when it’s done"), for: 3)
            }
        } else {
            began = nil
        }
    }
    nonisolated static func working() -> Bool {
        var p = [pid_t](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&p, Int32(p.count * 4)))
        for x in p.prefix(max(0, n)) {
            var b = [CChar](repeating: 0, count: 64)
            proc_name(x, &b, 64)
            if ["SWBBuildService", "XCBBuildService"].contains(String(cString: b)) {
                var k = [pid_t](repeating: 0, count: 64)
                if proc_listchildpids(x, &k, 256) > 0 { return true }
            }
        }
        return false
    }
    func check(_ root: URL, _ tell: ((Result) -> Void)? = nil) {
        let say = tell ?? { Islands.shared.show(Builds.toast($0), for: 5) }
        for d in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        {
            let m = d.appendingPathComponent("Logs/Build/LogStoreManifest.plist")
            guard let t = (try? FileManager.default.attributesOfItem(atPath: m.path))?[.modificationDate] as? Date, seen[m.path] != t else {
                continue
            }
            seen[m.path] = t
            guard let x = try? Data(contentsOf: m) else { continue }
            if let r = Self.parse(x).last, r.ended > since {
                since = r.ended
                say(r)
            }
        }
    }
}
