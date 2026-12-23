import Combine
import SwiftUI

/// Small cards that sit on the desktop, behind every window.
@MainActor
final class Widgets: ObservableObject {
    static let shared = Widgets()
    enum Kind: String, CaseIterable, Codable, Identifiable {
        case clock, weather, music, calendar, battery, system, todo, photo, world, sun
        var id: String { rawValue }
        var label: String {
            [
                "world": "World Clock", "sun": "Sunrise", "clock": "Clock", "weather": "Weather", "music": "Now Playing",
                "calendar": "Calendar", "battery": "Batteries", "system": "System", "todo": "To-Do", "photo": "Photo",
            ][rawValue]!
        }
        var symbol: String {
            [
                "world": "globe.americas.fill", "sun": "sunrise.fill", "clock": "clock.fill", "weather": "cloud.sun.fill",
                "music": "music.note", "calendar": "calendar", "battery": "battery.100percent",
                "system": "gauge.with.dots.needle.50percent", "todo": "checkmark.circle", "photo": "photo.fill",
            ][rawValue]!
        }
        var wide: Bool { [.weather, .music, .calendar, .todo, .world].contains(self) }
        var size: NSSize { NSSize(width: wide ? 336 : 160, height: 160) }
    }
    struct Spot: Codable, Equatable { var x: Double, y: Double }
    let spots = Saved("widgets", [String: Spot]())
    let photo = Saved("widget-photo", "")
    private var panels: [Kind: IslandPanel] = [:]
    private var tokens: [NSObjectProtocol] = []
    @Published var moving = false { didSet { panels.values.forEach { $0.isMovableByWindowBackground = moving } } }

    func on(_ k: Kind) -> Bool { spots.value[k.rawValue] != nil }
    func toggle(_ k: Kind) {
        if on(k) {
            spots.value[k.rawValue] = nil
        } else {
            if k == .photo, !pickPhoto() { return }
            spots.value[k.rawValue] = free(k)
        }
        update()
        objectWillChange.send()
    }
    /// The first gap down the left side of the main display.
    private func free(_ k: Kind) -> Spot {
        let s = (NSScreen.screens.first ?? NSScreen.main!).visibleFrame
        let taken = panels.values.map(\.frame)
        for y in stride(from: s.maxY - 176, through: s.minY, by: -176) {
            for x in stride(from: s.minX + 16, through: s.maxX - k.size.width, by: 176) {
                let r = NSRect(origin: NSPoint(x: x, y: y), size: k.size)
                if !taken.contains(where: { $0.insetBy(dx: -8, dy: -8).intersects(r) }) { return Spot(x: x, y: y) }
            }
        }
        return Spot(x: s.minX + 16, y: s.maxY - 176)
    }
    func update() {
        for (k, p) in panels where !on(k) {
            p.orderOut(nil)
            panels[k] = nil
        }
        for k in Kind.allCases where panels[k] == nil { if let s = spots.value[k.rawValue] { panels[k] = show(k, s) } }
        Hub.shared.load.watch(on(.system), by: "widgets")
        if on(.calendar) { Hub.shared.agenda.refresh() }
        if on(.weather) || on(.sun) { Hub.shared.weather.refresh() }
        if on(.battery) { Hub.shared.devices.refresh() }
    }
    private func show(_ k: Kind, _ s: Spot) -> IslandPanel {
        var r = NSRect(origin: NSPoint(x: s.x, y: s.y), size: k.size)
        if !NSScreen.screens.contains(where: { $0.frame.intersects(r) }) {
            let f = free(k)
            r.origin = NSPoint(x: f.x, y: f.y)
        }  // its display is gone
        let p = IslandPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = moving
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        p.contentView = FirstMouseHosting(rootView: WidgetView(kind: k))
        p.orderFrontRegardless()
        tokens.append(
            NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) {
                [weak self, weak p] _ in
                MainActor.assumeIsolated {
                    if let p, let self, self.on(k), self.moving { self.spots.value[k.rawValue] = Spot(x: p.frame.minX, y: p.frame.minY) }
                }
            })
        return p
    }
    @discardableResult func pickPhoto() -> Bool {
        let o = NSOpenPanel()
        o.allowedContentTypes = [.image]
        NSApp.activate(ignoringOtherApps: true)
        guard o.runModal() == .OK, let u = o.url else { return false }
        photo.value = u.path
        return true
    }
}

struct WidgetView: View {
    let kind: Widgets.Kind
    @ObservedObject private var all = Widgets.shared
    @ObservedObject private var media = Hub.shared.media
    @ObservedObject private var weather = Hub.shared.weather
    @ObservedObject private var agenda = Hub.shared.agenda
    @ObservedObject private var battery = Hub.shared.battery
    @ObservedObject private var devices = Hub.shared.devices
    @ObservedObject private var load = Hub.shared.load
    @ObservedObject private var todos = Hub.shared.todos
    @ObservedObject private var photo = Widgets.shared.photo
    @ObservedObject private var cities = Cities.shared.list
    @AppStorage("glassWidgets") private var glass = false
    private let hourly = Timer.publish(every: 900, on: .main, in: .common).autoconnect()
    var body: some View {
        content.padding(kind == .photo ? 0 : 16).frame(width: kind.size.width, height: kind.size.height, alignment: .topLeading)
            .background {
                if glass {
                    Glass()
                    Color.black.opacity(0.35)
                } else {
                    Color(white: 0.09)
                }
            }.clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)).foregroundStyle(.white)
            .overlay { if all.moving { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Look.accent, lineWidth: 2) } }
            .contextMenu {
                Button(all.moving ? "Lock Widgets" : "Move Widgets") { all.moving.toggle() }
                if kind == .photo { Button("Choose Photo…") { all.pickPhoto() } }
                Button("Remove \(kind.label)") { all.toggle(kind) }
            }
            .onReceive(hourly) { _ in
                switch kind {
                case .weather, .sun: weather.refresh()
                case .calendar: agenda.refresh()
                case .battery: devices.refresh()
                default: break
                }
            }
    }
    private func dim(_ s: String) -> some View { Text(s).font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1) }
    @ViewBuilder private var content: some View {
        switch kind {
        case .clock:
            TimelineView(.everyMinute) { c in
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.date, format: .dateTime.weekday(.wide)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.accent)
                    Text(c.date, format: .dateTime.day().month(.wide)).font(.system(size: 13)).foregroundStyle(Look.dim)
                    Spacer()
                    Text(c.date, style: .time).font(.system(size: 34, weight: .semibold)).monospacedDigit().minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
            }
        case .weather:
            if let n = weather.now {
                VStack(alignment: .leading) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(n.place).font(.system(size: 13, weight: .semibold))
                            Text("\(n.temp)°").font(.system(size: 38, weight: .semibold))
                        }
                        Spacer()
                        Image(systemName: Weather.describe(n.code, day: n.day).symbol).symbolRenderingMode(.multicolor).font(
                            .system(size: 26))
                    }
                    Spacer()
                    HStack {
                        ForEach(Array(n.hours.prefix(5).enumerated()), id: \.offset) { _, h in
                            VStack(spacing: 3) {
                                dim(h.label)
                                Text("\(h.temp)°").font(.system(size: 13, weight: .semibold))
                            }.frame(maxWidth: .infinity)
                        }
                    }
                }
            } else {
                empty("cloud.sun", "Add a city in Settings")
            }
        case .music:
            if let t = media.track {
                HStack(spacing: 14) {
                    Group {
                        if let a = media.art {
                            Image(nsImage: a).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Rectangle().fill(Look.raised).overlay(Image(systemName: "music.note"))
                        }
                    }.frame(width: 128, height: 128).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                        dim(t.artist)
                        Spacer()
                        Transport(media: media, size: 15).frame(maxWidth: .infinity)
                    }.padding(.vertical, 4)
                }
            } else {
                empty("music.note", "Nothing is playing")
            }
        case .calendar:
            VStack(alignment: .leading, spacing: 8) {
                Text(Date(), format: .dateTime.weekday(.wide).day()).font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.accent)
                if !agenda.allowed { Pill("Allow Calendar") { agenda.ask() } } else if agenda.week.isEmpty { dim("Nothing this week") }
                ForEach(agenda.week.prefix(3)) { e in
                    HStack(spacing: 8) {
                        Capsule().fill(e.color).frame(width: 3, height: 28)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(e.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            dim(e.allDay ? "All day" : e.start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                        }
                    }
                }
            }
        case .battery:
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: battery.charging ? "bolt.fill" : "laptopcomputer").font(.system(size: 16)).foregroundStyle(
                    battery.charging ? .green : .white)
                Text(battery.percent.map { "\($0)%" } ?? "Power").font(.system(size: 32, weight: .semibold)).monospacedDigit()
                Spacer(minLength: 0)
                ForEach(devices.list.prefix(2)) { d in
                    HStack {
                        dim(d.name)
                        Spacer()
                        Text("\(d.level)%").font(.system(size: 12, weight: .semibold))
                    }
                }
            }
        case .system:
            VStack(alignment: .leading, spacing: 10) {
                ForEach([("CPU", load.cpu), ("Memory", load.memory), ("GPU", load.gpu ?? 0)], id: \.0) { n, v in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(n).font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text("\(Int(v * 100))%").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        }
                        GeometryReader { g in
                            Capsule().fill(Look.raised).overlay(alignment: .leading) {
                                Capsule().fill(v > 0.85 ? Look.accent : .white).frame(width: max(4, g.size.width * min(1, v)))
                            }
                        }.frame(height: 5)
                    }
                }
            }
        case .todo:
            VStack(alignment: .leading, spacing: 9) {
                Text("To-Do").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.accent)
                if todos.value.allSatisfy(\.done) { dim("All done") }
                ForEach(todos.value.filter { !$0.done }.prefix(4)) { t in
                    Button {
                        if let i = todos.value.firstIndex(where: { $0.id == t.id }) { todos.value[i].done = true }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "circle").font(.system(size: 13)).foregroundStyle(Look.dim)
                            Text(t.text).font(.system(size: 13)).lineLimit(1)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        case .world:
            if cities.value.isEmpty {
                empty("globe.americas.fill", "Add cities in World Clock")
            } else {
                TimelineView(.everyMinute) { c in
                    VStack(alignment: .leading, spacing: 0) {
                        Text("World Clock").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.accent)
                        Spacer(minLength: 6)
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(cities.value.prefix(4)) { x in
                                VStack(alignment: .leading, spacing: 4) {
                                    Image(systemName: x.light(c.date) ? "sun.max.fill" : "moon.fill").font(.system(size: 13))
                                        .foregroundStyle(x.light(c.date) ? .yellow : Look.dim)
                                    Text(x.time(c.date)).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1)
                                        .minimumScaleFactor(0.6)
                                    Text(x.name).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                                    dim(x.short(at: c.date))
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        case .sun:
            if let s = weather.now?.sun {
                TimelineView(.everyMinute) { c in
                    let k = Double(s.now(c.date) - s.rise) / Double(s.set - s.rise)
                    let up = (0...1).contains(k)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(up ? "Sunset" : "Sunrise").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.accent)
                        Text(up ? s.setText : s.riseText).font(.system(size: 24, weight: .semibold)).monospacedDigit().lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer(minLength: 0)
                        GeometryReader { g in
                            let w = g.size.width
                            let h = g.size.height
                            Path { p in
                                p.move(to: CGPoint(x: 0, y: h))
                                p.addQuadCurve(to: CGPoint(x: w, y: h), control: CGPoint(x: w / 2, y: -h * 0.8))
                            }.stroke(Look.raised, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            if up {
                                Circle().fill(.yellow).frame(width: 14, height: 14).position(x: w * k, y: h - 2 * k * (1 - k) * h * 1.8)
                            }
                        }.frame(height: 40)
                        dim(up ? "Rose at \(s.riseText)" : "Sets at \(s.setText)").padding(.top, 6)
                    }
                }
            } else {
                empty("sunrise.fill", "Add a city in Settings")
            }
        case .photo:
            if let i = NSImage(contentsOfFile: photo.value) {
                Image(nsImage: i).resizable().aspectRatio(contentMode: .fill).frame(width: 160, height: 160)
            } else {
                empty("photo", "Choose a photo").padding(16)
            }
        }
    }
    private func empty(_ s: String, _ t: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: s).font(.system(size: 22)).foregroundStyle(Look.dim)
            Text(t).font(.system(size: 13, weight: .medium)).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WidgetsTab: View {
    @ObservedObject private var all = Widgets.shared
    var body: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(Widgets.Kind.allCases) { k in Tile(symbol: k.symbol, label: k.label, on: all.on(k)) { all.toggle(k) } }
            }
            HStack {
                Text("Widgets sit on your desktop, behind your windows.").font(.system(size: 12)).foregroundStyle(Look.dim)
                Spacer()
                Pill(all.moving ? "Lock in Place" : "Move Widgets") { all.moving.toggle() }
            }
            Spacer(minLength: 0)
        }
    }
}
