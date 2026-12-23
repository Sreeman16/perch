import SwiftUI

/// Beside the notch while nothing is happening.
@MainActor
enum Beside {
    static let choices = [
        ("none", "Nothing"), ("clock", "Clock"), ("battery", "Battery"), ("sales", "Today’s sales"), ("vpn", "VPN while connected"),
    ]
    nonisolated static var showing: Bool { Prefs.beside != "none" }
    struct Left: View {
        @ObservedObject private var battery = Hub.shared.battery
        @ObservedObject private var vpn = VPN.shared
        @ObservedObject private var sales = Sales.shared
        var body: some View {
            Group {
                switch Prefs.beside {
                case "clock": TimelineView(.everyMinute) { c in Text(c.date, format: .dateTime.weekday(.abbreviated).day()) }
                case "battery":
                    Image(systemName: battery.charging ? "bolt.fill" : battery.plugged ? "powerplug.fill" : "battery.75percent")
                        .foregroundStyle(battery.plugged ? .green : .white)
                case "sales": if !sales.today.isEmpty { Image(systemName: "bag.fill").foregroundStyle(.green) }
                case "vpn": if !vpn.names.isEmpty { Image(systemName: "lock.shield.fill").foregroundStyle(.green) }
                default: EmptyView()
                }
            }.font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
        }
    }
    struct Right: View {
        @ObservedObject private var battery = Hub.shared.battery
        @ObservedObject private var vpn = VPN.shared
        @ObservedObject private var sales = Sales.shared
        var body: some View {
            Group {
                switch Prefs.beside {
                case "clock": TimelineView(.everyMinute) { c in Text(c.date, style: .time) }
                case "battery": Text(battery.percent.map { "\($0)%" } ?? "")
                case "sales":
                    Text(
                        Sales.total(sales.today).map {
                            Sales.value($0.amount, $0.currency).formatted(.currency(code: $0.currency).precision(.fractionLength(0)))
                        } ?? "")
                case "vpn": Text(vpn.names.first ?? "")
                default: EmptyView()
                }
            }.font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 4)
        }
    }
}

struct Art: View {
    @ObservedObject var media: Media
    var side: CGFloat
    var body: some View {
        ZStack {
            if let a = media.art {
                Image(nsImage: a).resizable().interpolation(.high).scaledToFill()
            } else {
                Look.raised
                Image(systemName: "music.note").font(.system(size: side * 0.42, weight: .medium)).foregroundStyle(Look.dim)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: max(5, side * 0.14), style: .continuous))
    }
}

/// Decoration that says "playing". It isn't listening to the sound.
struct Bars: View {
    var color: Color
    var body: some View { BarLayers(color: NSColor(color)).frame(width: 18, height: 14) }
}

/// The system moves these by itself, so they cost Perch nothing while music plays.
struct BarLayers: NSViewRepresentable {
    let color: NSColor
    final class Host: NSView {
        let bars = (0..<4).map { _ in CALayer() }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for (i, b) in bars.enumerated() {
                b.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 14)
                b.cornerRadius = 1.25
                b.position = CGPoint(x: 1.25 + 5 * Double(i) + 0.25, y: 7)
                layer?.addSublayer(b)
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: 18, height: 14) }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        /// Animations are dropped when a view leaves its window, so they start again here.
        override func viewDidMoveToWindow() {
            for (i, b) in bars.enumerated() {
                b.removeAllAnimations()
                b.bounds.size.height = [8, 13, 6, 10][i]
                guard window != nil, !Look.calm else { continue }
                let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
                a.values = [[5, 13, 7, 11, 5], [12, 5, 14, 8, 12], [6, 11, 4, 13, 6], [13, 7, 10, 4, 13]][i]
                a.duration = [1.1, 0.95, 1.25, 1.05][i]
                a.repeatCount = .infinity
                a.calculationMode = .cubic
                b.add(a, forKey: "move")
            }
        }
    }
    func makeNSView(context: Context) -> Host { Host(frame: NSRect(x: 0, y: 0, width: 18, height: 14)) }
    func updateNSView(_ v: Host, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.bars.forEach { $0.backgroundColor = color.cgColor }
        CATransaction.commit()
    }
}

struct Ring: View {
    var value: Double, width: CGFloat = 3, color = Look.accent
    var body: some View {
        ZStack {
            Circle().stroke(Look.raised, lineWidth: width)
            Circle().trim(from: 0, to: max(0.001, min(1, value))).stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct Wings: View {
    @ObservedObject var island: Island
    @ObservedObject var media: Media
    @ObservedObject var timer: Countdown
    var body: some View {
        let wing = island.wing(music: media.playing, timer: timer.active)
        HStack(spacing: 0) {
            Group {
                if media.playing {
                    HStack(spacing: 8) {
                        Art(media: media, side: island.notch.height - 12)
                        if Prefs.songTitle {
                            Text(media.track?.title ?? "").font(.system(size: 12, weight: .medium)).lineLimit(1).frame(
                                maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, Prefs.songTitle ? 9 : 0)
                } else if timer.active {
                    TimelineView(.periodic(from: .now, by: 1)) { c in
                        Ring(value: timer.fraction(at: c.date), width: 2.5).frame(width: 15, height: 15)
                    }
                } else if wing > 0 {
                    Beside.Left()
                }
            }
            .frame(width: wing)
            Spacer(minLength: 0)
            Group {
                if timer.active {
                    TimelineView(.periodic(from: .now, by: 1)) { c in
                        Text(clock(timer.remaining(at: c.date))).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(timer.running ? Look.accent : Look.dim)
                    }
                } else if media.playing {
                    Bars(color: media.tint)
                } else if wing > 0 {
                    Beside.Right()
                }
            }
            .padding(.trailing, wing > 100 ? 12 : 0)
            .frame(width: wing, alignment: wing > 100 ? .trailing : .center)
        }
        .frame(height: island.notch.height)
    }
}
