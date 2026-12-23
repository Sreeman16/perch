import SwiftUI

struct Home: View {
    @ObservedObject var media: Media
    @ObservedObject var timer: Countdown
    let act: (IslandController.Act) -> Void
    @ObservedObject private var agenda = Hub.shared.agenda
    @ObservedObject private var weather = Hub.shared.weather
    @ObservedObject private var load = Hub.shared.load
    @ObservedObject private var routine = Routine.shared
    @ObservedObject private var battery = Hub.shared.battery

    var body: some View {
        HStack(spacing: 8) {
            Card { titled("Weather", "cloud.sun.fill") { sky } }
            VStack(spacing: 8) {
                Card { titled("Now", "calendar", open: routine.steps.value.isEmpty ? .calendar : .routine) { event } }
                Card { titled("Timer", "timer", open: .timer) { countdown } }.frame(height: 118)
            }
            Card { titled("System", "gauge.with.dots.needle.50percent", open: .devices) { system } }
        }
        .onAppear { load.watch(true) }
        .onDisappear { load.watch(false) }
    }

    private func titled<C: View>(_ t: String, _ s: String, open: Tab? = nil, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                if let open { act(.tab(open)) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: s).font(.system(size: 11)).foregroundStyle(Look.dim)
                    Text(t).font(.system(size: 12.5, weight: .semibold))
                    Spacer(minLength: 0)
                    if open != nil {
                        Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Look.dim)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).allowsHitTesting(open != nil)
            c().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var event: some View {
        if !routine.steps.value.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                TimelineView(.everyMinute) { _ in
                    if let n = routine.next {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(n.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(n.time).font(.system(size: 12)).monospacedDigit().foregroundStyle(
                                n.start > Clock.minute(routine.now()) ? Look.dim : .green)
                        }
                    } else {
                        note("Nothing left in your routine today")
                    }
                }
                ForEach(agenda.next.prefix(1)) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(when(e, Date())).font(.system(size: 12)).monospacedDigit().foregroundStyle(Look.dim)
                    }
                }
            }
        } else if !agenda.allowed {
            VStack(alignment: .leading, spacing: 10) {
                note("See your next event here")
                Pill("Allow Calendar") { agenda.ask() }
            }
        } else if agenda.next.isEmpty {
            note("Nothing in the next two days")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(agenda.next.prefix(2)) { e in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            TimelineView(.everyMinute) { c in
                                Text(when(e, c.date)).font(.system(size: 12)).monospacedDigit().foregroundStyle(
                                    e.start > c.date ? Look.dim : .green)
                            }
                        }
                        Spacer(minLength: 0)
                        if let j = e.join { Pill("Join") { NSWorkspace.shared.open(j) } }
                    }
                }
            }
        }
    }
    private func when(_ e: Agenda.Event, _ now: Date) -> String {
        if e.start <= now { return "\(max(1, Int(e.end.timeIntervalSince(now) / 60))) min left" }
        return e.start.formatted(date: Calendar.current.isDateInToday(e.start) ? .omitted : .abbreviated, time: .shortened)
    }

    @ViewBuilder private var countdown: some View {
        if timer.active {
            TimelineView(.periodic(from: .now, by: 1)) { c in
                HStack(spacing: 10) {
                    Ring(value: timer.fraction(at: c.date)).frame(width: 32, height: 32)
                    Text(clock(timer.remaining(at: c.date))).font(.system(size: 22, weight: .semibold)).monospacedDigit().lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Round(timer.running ? "pause.fill" : "play.fill", timer.running ? "Pause" : "Resume") { timer.toggle() }
                }
                .frame(maxHeight: .infinity)
            }
        } else {
            HStack(spacing: 5) { ForEach([5, 15, 25], id: \.self) { m in Pill("\(m) min", pad: 9) { timer.start(Double(m) * 60) } } }.frame(
                maxHeight: .infinity)
        }
    }

    @ViewBuilder private var sky: some View {
        if let w = weather.now {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text("\(w.temp)°").font(.system(size: 34, weight: .regular)).monospacedDigit()
                    Spacer()
                    Image(systemName: Weather.describe(w.code, day: w.day).symbol).symbolRenderingMode(.multicolor).font(.system(size: 22))
                        .padding(.top, 8)
                }
                Text(Weather.describe(w.code, day: w.day).text).font(.system(size: 13, weight: .semibold))
                Text("\(w.place), \(w.high)° / \(w.low)°").font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1).padding(.top, 2)
                Spacer(minLength: 6)
                HStack(spacing: 0) {
                    ForEach(w.hours, id: \.label) { h in slot(h.label, Weather.describe(h.code, day: h.day).symbol, "\(h.temp)°", nil) }
                }
                Spacer(minLength: 6)
                HStack(spacing: 0) {
                    ForEach(w.days, id: \.label) { d in slot(d.label, Weather.describe(d.code, day: true).symbol, "\(d.high)°", "\(d.low)°")
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                note(weather.failed ? "Couldn’t find the weather. Check the city and your connection." : "Pick a city to see the forecast")
                Pill("Choose City") {
                    act(.close)
                    SettingsWindow.show()
                }
            }
        }
    }
    private func slot(_ a: String, _ symbol: String, _ b: String, _ c: String?) -> some View {
        VStack(spacing: 4) {
            Text(a).font(.system(size: 10.5)).foregroundStyle(Look.dim).lineLimit(1).fixedSize()
            Image(systemName: symbol).symbolRenderingMode(.multicolor).font(.system(size: 12)).frame(height: 14)
            Text(b).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
            if let c { Text(c).font(.system(size: 11)).monospacedDigit().foregroundStyle(Look.dim) }
        }
        .frame(maxWidth: .infinity)
    }

    private var system: some View {
        let total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                gauge("CPU", load.cpu, .orange, load.gpu.map { "GPU \(Int(($0 * 100).rounded()))%" } ?? "")
                gauge("Memory", load.memory, .purple, String(format: "%.0f of %.0f GB", load.memory * total, total))
            }
            Spacer(minLength: 8)
            Graph(values: load.history).stroke(Color.orange, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)).frame(
                height: 54
            ).accessibilityHidden(true)
            Spacer(minLength: 8)
            if let p = battery.percent {
                HStack(spacing: 7) {
                    Image(systemName: battery.charging ? "bolt.fill" : battery.plugged ? "powerplug.fill" : "battery.75percent").font(
                        .system(size: 12)
                    ).foregroundStyle(battery.plugged ? .green : p <= 20 ? Look.accent : .white)
                    Text("\(p)%").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Text(battery.charging ? "Charging" : battery.plugged ? "Plugged in" : "On battery").font(.system(size: 12))
                        .foregroundStyle(Look.dim)
                }
            }
        }
    }
    private func gauge(_ n: String, _ v: Double, _ c: Color, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Ring(value: v, width: 3.5, color: c).frame(width: 24, height: 24)
                Text("\(Int((v * 100).rounded()))%").font(.system(size: 16, weight: .semibold)).monospacedDigit().fixedSize()
            }
            Text(n).font(.system(size: 12, weight: .medium))
            Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(Look.dim).lineLimit(1).fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .ignore).accessibilityLabel(
            "\(n) \(Int(v * 100)) percent")
    }
    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 12.5)).foregroundStyle(Look.dim).fixedSize(horizontal: false, vertical: true)
    }
}

/// Processor use over the last minute.
struct Graph: Shape {
    var values: [Double]
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (i, v) in values.enumerated() {
            let q = CGPoint(x: r.maxX - CGFloat(values.count - 1 - i) * r.width / 39, y: r.maxY - r.height * min(max(v, 0), 1))
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        return p
    }
}
