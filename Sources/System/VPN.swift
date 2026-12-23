import Network
import QuartzCore
import SwiftUI

@MainActor
final class VPN: ObservableObject {
    static let shared = VPN()
    @Published private(set) var names: [String] = []
    private let monitor = NWPathMonitor()
    private var started = false, first = true
    nonisolated static func parse(_ s: String) -> [String] {
        s.split(separator: "\n").compactMap { l in
            guard l.contains("(Connected)"), let a = l.firstIndex(of: "\""), let b = l[l.index(after: a)...].firstIndex(of: "\"") else {
                return nil
            }
            return String(l[l.index(after: a)..<b])
        }
    }
    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 600_000_000)
                await VPN.shared.check()
            }
        }
        monitor.start(queue: .global())
    }
    private func check() async {
        let now = Self.parse(await Shell.run("/usr/sbin/scutil", ["--nc", "list"]).out)
        let old = names
        names = now
        defer { first = false }
        guard !first, Prefs.showVPN else { return }
        for n in now where !old.contains(n) {
            Islands.shared.show(Toast(symbol: "lock.shield.fill", title: n, detail: "VPN is connected", color: .green), for: 3)
        }
        for n in old where !now.contains(n) {
            Islands.shared.show(Toast(symbol: "lock.open.fill", title: n, detail: "VPN is disconnected", color: .orange), for: 4)
        }
    }
}
