import SwiftUI

@MainActor
final class Countdown: ObservableObject {
    @Published private(set) var total: TimeInterval = 0
    @Published private(set) var end: Date?  // running
    @Published private(set) var left: TimeInterval = 0  // paused
    var onDone: (TimeInterval) -> Void = { _ in }
    private var alarm: Timer?

    var active: Bool { end != nil || left > 0 }
    var running: Bool { end != nil }
    func remaining(at now: Date) -> TimeInterval { end.map { max(0, $0.timeIntervalSince(now)) } ?? left }
    func fraction(at now: Date) -> Double { total > 0 ? remaining(at: now) / total : 0 }

    func start(_ seconds: TimeInterval) {
        total = seconds
        run(seconds)
    }
    private func run(_ s: TimeInterval) {
        alarm?.invalidate()
        left = 0
        end = Date().addingTimeInterval(s)
        let t = Timer(timeInterval: s, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.finish() } }
        RunLoop.main.add(t, forMode: .common)
        alarm = t
    }
    func toggle() {
        if let e = end {
            alarm?.invalidate()
            left = max(0.1, e.timeIntervalSinceNow)
            end = nil
        } else if left > 0 {
            run(left)
        }
    }
    func add(_ s: TimeInterval) {
        guard active else { return start(s) }
        let r = remaining(at: Date()) + s
        total = max(total, r)
        if running { run(r) } else { left = r }
    }
    func stop() {
        alarm?.invalidate()
        end = nil
        left = 0
        total = 0
    }
    private func finish() {
        let t = total
        stop()
        onDone(t)
    }
}

struct TimerTab: View {
    @ObservedObject var timer: Countdown
    @ObservedObject private var pomodoro = Hub.shared.pomodoro
    @ObservedObject private var sounds = Hub.shared.ambience
    @AppStorage("focusMinutes") private var focus = 25.0
    @State private var watch: Date?
    @State private var held = 0.0
    @State private var stopwatch = false
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 36) {
                TimelineView(.periodic(from: .now, by: stopwatch ? 0.1 : 1)) { c in
                    ZStack {
                        Ring(value: stopwatch ? 0 : timer.fraction(at: c.date), width: 8)
                        VStack(spacing: 2) {
                            Text(stopwatch ? lap(c.date) : timer.active ? clock(timer.remaining(at: c.date)) : "0:00").font(
                                .system(size: 34, weight: .semibold)
                            ).monospacedDigit().foregroundStyle(timer.active || stopwatch ? .white : Look.dim)
                            if let p = pomodoro.phase, !stopwatch { Text(p.label).font(.system(size: 12.5)).foregroundStyle(Look.dim) }
                        }
                    }
                }
                .frame(width: 172, height: 172)
                VStack(alignment: .leading, spacing: 14) {
                    if stopwatch {
                        HStack(spacing: 10) {
                            Round(watch == nil ? "play.fill" : "pause.fill", watch == nil ? "Start" : "Pause", side: 44) {
                                if let w = watch {
                                    held += Date().timeIntervalSince(w)
                                    watch = nil
                                } else {
                                    watch = Date()
                                }
                            }
                            Round("arrow.counterclockwise", "Reset", side: 44) {
                                held = 0
                                if watch != nil { watch = Date() }
                            }
                        }
                        Pill("Back to Timer") { stopwatch = false }
                    } else if timer.active {
                        HStack(spacing: 10) {
                            Round(timer.running ? "pause.fill" : "play.fill", timer.running ? "Pause" : "Resume", side: 44) {
                                timer.toggle()
                            }
                            Round("stop.fill", "Stop", side: 44) {
                                pomodoro.stop()
                                timer.stop()
                            }
                            if pomodoro.phase != nil {
                                Round("forward.end.fill", "Skip to the next part", side: 44) { pomodoro.finished(timer) }
                            }
                        }
                        HStack(spacing: 8) { ForEach([1, 5, 10], id: \.self) { m in Pill("+\(m) min") { timer.add(Double(m) * 60) } } }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach([[1, 5, 10], [15, 25, 50]], id: \.self) { row in
                                HStack(spacing: 8) { ForEach(row, id: \.self) { m in Pill("\(m) min") { timer.start(Double(m) * 60) } } }
                            }
                        }
                        HStack(spacing: 8) {
                            Pill("Pomodoro, \(Int(focus)) min") { pomodoro.start(timer) }
                            Pill("Stopwatch") { stopwatch = true }
                        }
                        Text(pomodoro.today == 1 ? "1 focus session today" : "\(pomodoro.today) focus sessions today").font(
                            .system(size: 12)
                        ).foregroundStyle(Look.dim)
                    }
                }
                .frame(width: 260, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                Text("Background sound").font(.system(size: 12)).foregroundStyle(Look.dim)
                ForEach(Ambience.Kind.allCases, id: \.self) { k in
                    Tile(symbol: sounds.playing == k ? "stop.fill" : "waveform", label: k.label, on: sounds.playing == k, height: 48) {
                        sounds.toggle(k)
                    }.frame(width: 96)
                }
            }
        }
    }
    private func lap(_ now: Date) -> String {
        let s = held + (watch.map { now.timeIntervalSince($0) } ?? 0)
        return clock(s.rounded(.down)) + String(format: ".%d", Int(s * 10) % 10)
    }
}
