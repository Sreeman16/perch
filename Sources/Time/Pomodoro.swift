import CoreMediaIO
import SwiftUI

@MainActor
final class Pomodoro: ObservableObject {
    enum Phase {
        case focus, rest, longRest
        var label: String { self == .focus ? "Focus" : self == .rest ? "Break" : "Long break" }
    }
    struct Tally: Codable { var day = "", count = 0 }
    @Published private(set) var phase: Phase?
    @Published private(set) var round = 0
    let tally = Saved("pomodoro", Tally())
    var today: Int { tally.value.day == Usage.key(Date()) ? tally.value.count : 0 }
    static func minutes(_ p: Phase) -> Double { p == .focus ? Prefs.focusMinutes : p == .rest ? Prefs.breakMinutes : 15 }
    func start(_ t: Countdown) {
        round = 0
        begin(.focus, t)
    }
    private func begin(_ p: Phase, _ t: Countdown) {
        phase = p
        t.start(Self.minutes(p) * 60)
    }
    /// Moves to the next part. Every fourth break is a long one.
    func finished(_ t: Countdown) {
        guard let p = phase else { return }
        if p == .focus {
            round += 1
            let k = Usage.key(Date())
            tally.value = Tally(day: k, count: today + 1)
            begin(round % 4 == 0 ? .longRest : .rest, t)
        } else {
            begin(.focus, t)
        }
    }
    func stop() { phase = nil }
}
