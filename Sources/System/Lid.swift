import SwiftUI

/// macOS only allows this to an administrator, so the helper does it, and undoes it by itself if Perch stops asking.
@MainActor
final class Lid: ObservableObject {
    static let shared = Lid()
    @Published private(set) var on = false
    @Published private(set) var problem: String?
    private var renew: Timer?
    func toggle() {
        if on { return stop() }
        guard Fans.installed else {
            Fans.shared.install { if $0 { Lid.shared.toggle() } else { Lid.shared.problem = "The helper wasn’t installed" } }
            return
        }
        push { ok in
            self.on = ok
            self.problem = ok ? nil : "The helper didn’t answer. Install it again."
            Islands.shared.show(
                Toast(
                    symbol: ok ? "laptopcomputer" : "exclamationmark.triangle.fill",
                    title: ok ? "Awake with the lid closed" : "Couldn’t keep it awake",
                    detail: ok ? "Until you turn it off, or the battery reaches 10%" : nil), for: 4)
            guard ok else { return }
            self.renew = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in MainActor.assumeIsolated { Lid.shared.tick() } }
        }
    }
    func stop() {
        renew?.invalidate()
        renew = nil
        if on {
            on = false
            Fans.shared.send("lid 0") { _ in }
        }
    }
    private func tick() {
        let b = Hub.shared.battery
        if let p = b.percent, p <= 10, !b.plugged { return stop() }
        push { ok in
            if !ok, self.on {
                self.stop()
                self.problem = "The Mac got hot, so it can sleep again"
            }
        }
    }
    private func push(_ f: @escaping @MainActor (Bool) -> Void) { Fans.shared.send("lid 1", f) }
}
