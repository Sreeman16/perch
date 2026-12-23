import SwiftUI

/// Something to press in a message.
struct Choice: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let run: @MainActor () -> Void
    static func == (a: Choice, b: Choice) -> Bool { a.id == b.id }
}

/// Peek and messages.
struct Peek: View {
    @ObservedObject var island: Island
    @ObservedObject var media: Media
    @ObservedObject var timer: Countdown
    let act: (IslandController.Act) -> Void
    var body: some View {
        HStack(spacing: 12) {
            if let t = media.track {
                Art(media: media, side: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(t.artist).font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1)
                }
                Spacer(minLength: 8)
                Transport(media: media, size: 15)
            } else if timer.active {
                TimelineView(.periodic(from: .now, by: 1)) { c in
                    HStack(spacing: 12) {
                        Ring(value: timer.fraction(at: c.date)).frame(width: 30, height: 30)
                        Text(clock(timer.remaining(at: c.date))).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                    }
                }
                Spacer()
                Round(timer.running ? "pause.fill" : "play.fill", timer.running ? "Pause" : "Resume") { timer.toggle() }
                Round("xmark", "Stop timer") { timer.stop() }
            } else {
                TimelineView(.everyMinute) { c in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.date, format: .dateTime.weekday(.wide).day().month(.wide)).font(.system(size: 13, weight: .semibold))
                        Text(Routine.shared.next.map { "\($0.title), \(Clock.show($0.start))" } ?? "Click to open").font(.system(size: 12))
                            .foregroundStyle(Look.dim).lineLimit(1)
                    }
                }
                Spacer()
                Text(Date(), style: .time).font(.system(size: 17, weight: .semibold)).monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .padding(.top, island.notch.height - 3)
    }
}

struct ToastView: View {
    @ObservedObject var island: Island
    var body: some View {
        if let t = island.toast, !t.due.isEmpty {
            RemindCard(island: island, due: t.due)
        } else if let t = island.toast, let x = t.long {
            LongToast(island: island, toast: t, text: x)
        } else if let t = island.toast {
            HStack(spacing: 12) {
                Image(systemName: t.symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(t.color)
                    .frame(width: t.level != nil ? 24 : 34, height: t.level != nil ? 24 : 34)
                    .background(Circle().fill(t.level != nil ? .clear : t.color.opacity(0.2)))
                if let l = t.level {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Look.raised)
                            Capsule().fill(t.color).frame(width: max(5, g.size.width * l))
                        }
                    }
                    .frame(height: 5)
                    Text("\(Int((l * 100).rounded()))").font(.system(size: 12.5, weight: .semibold)).monospacedDigit().frame(
                        width: 28, alignment: .trailing)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if let d = t.detail { Text(d).font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    ForEach(t.choices) { c in Pill(c.title) { island.answer(c) } }
                    if t.tab != nil {
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Look.dim)
                    }
                }
            }
            .padding(.horizontal, t.level != nil ? 18 : 14)
            .frame(height: t.level != nil ? 34 : 54)
            .padding(.top, island.notch.height - 2)
            .accessibilityElement(children: t.choices.isEmpty ? .combine : .contain)
            .accessibilityLabel(t.title)
        }
    }
}
