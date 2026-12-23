import CoreMediaIO
import SwiftUI

struct ActivityTab: View {
    @ObservedObject private var s = Hub.shared.screenTime
    @ObservedObject private var log = Hub.shared.screenTime.log
    @AppStorage("screenTime") private var on = false
    var body: some View {
        if !on {
            Empty(
                symbol: "hourglass", title: "See where today went",
                detail: "Counts the minutes each app is in front. Only the totals for today are kept, on this Mac.", button: "Turn On"
            ) {
                on = true
                s.update()
            }
        } else if s.top.isEmpty {
            Empty(symbol: "hourglass", title: "Counting from now")
        } else {
            let all = log.value.apps.values.reduce(0, +)
            let most = s.top[0].1
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(time(all)).font(.system(size: 26, weight: .semibold))
                    Text("today, \(log.value.clicks) clicks").font(.system(size: 13)).foregroundStyle(Look.dim)
                    Spacer()
                    Pill("Clear") { s.clear() }
                }.padding(.leading, 4)
                Rows {
                    ForEach(s.top.prefix(12), id: \.0) { n, v in
                        Row {
                            Text(n).lineLimit(1).frame(width: 150, alignment: .leading)
                            GeometryReader { g in
                                Capsule().fill(Look.dim).frame(width: max(4, g.size.width * v / most), height: 5).frame(
                                    maxHeight: .infinity)
                            }
                            Text(time(v)).monospacedDigit().foregroundStyle(Look.dim).frame(width: 70, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
    private func time(_ s: Double) -> String {
        let m = Int(s / 60)
        return m < 60 ? "\(max(m, 0)) min" : "\(m / 60) hr \(m % 60) min"
    }
}

@MainActor
final class ScreenTime: ObservableObject {
    struct Log: Codable { var day = "", apps: [String: Double] = [:], clicks = 0 }
    let log = Saved("screentime", Log())
    private var timer: Timer?, monitor: Any?
    func update() {
        timer?.invalidate()
        timer = nil
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        guard Prefs.screenTime else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick(15) } }
        timer?.tolerance = 3
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.today()
                self?.log.value.clicks += 1
            }
        }
    }
    private func today() {
        let k = Usage.key(Date())
        if log.value.day != k { log.value = Log(day: k) }
    }
    private func tick(_ s: Double) {
        guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 120,
            let a = NSWorkspace.shared.frontmostApplication?.localizedName, a != "loginwindow"
        else { return }
        today()
        log.value.apps[a, default: 0] += s
    }
    var top: [(String, Double)] { log.value.apps.sorted { $0.value > $1.value }.map { ($0.key, $0.value) } }
    func clear() { log.value = Log() }
}
