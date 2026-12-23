import SwiftUI

/// Covers every display when a meeting starts, and counts down to the next one in the menu bar.
@MainActor
final class Meetings: NSObject {
    static let shared = Meetings()
    private var tick: Timer?, item: NSStatusItem?, windows: [NSPanel] = [], told: Set<String> = []
    func update() {
        tick?.invalidate()
        tick = nil
        if !Prefs.nextInMenuBar, let i = item {
            NSStatusBar.system.removeStatusItem(i)
            item = nil
        }
        guard Prefs.nextInMenuBar || Prefs.fullAlert else { return }
        tick = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in MainActor.assumeIsolated { Meetings.shared.look() } }
        tick?.tolerance = 3
        look()
    }
    nonisolated static func away(_ s: TimeInterval) -> String {
        let m = Int((s / 60).rounded(.up))
        return s <= 0 ? "now" : m < 60 ? "in \(m)m" : m < 1440 ? "in \(m / 60)h\(m % 60 == 0 ? "" : " \(m % 60)m")" : "in \(m / 1440)d"
    }
    private func look() {
        let a = Hub.shared.agenda
        a.refresh()
        if Prefs.nextInMenuBar {
            if item == nil {
                item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item?.button?.target = self
                item?.button?.action = #selector(open)
            }
            let n = a.next.first { $0.end > Date() && $0.start.timeIntervalSinceNow > -600 }
            item?.button?.title =
                n.map { ($0.title.count > 22 ? $0.title.prefix(21) + "…" : $0.title) + " " + Self.away($0.start.timeIntervalSinceNow) }
                ?? "No events"
        }
        if Prefs.fullAlert,
            let e = a.next.first(where: { $0.join != nil && !told.contains($0.id) && (-60...45).contains($0.start.timeIntervalSinceNow) })
        {
            told.insert(e.id)
            cover(e)
        }
    }
    @objc private func open() {
        Islands.shared.active?.open(.calendar)
        Islands.shared.active?.island.pinned = true
    }
    func cover(_ e: Agenda.Event) {
        uncover()
        for s in NSScreen.screens {
            let p = IslandPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .screenSaver
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.appearance = NSAppearance(named: .darkAqua)
            p.contentView = FirstMouseHosting(
                rootView: MeetingView(event: e) { [weak self] j in
                    self?.uncover()
                    if j, let u = e.join { NSWorkspace.shared.open(u) }
                })
            p.orderFrontRegardless()
            windows.append(p)
        }
        windows.first?.makeKey()
    }
    var covering: Bool { !windows.isEmpty }
    func uncover() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }
}

struct MeetingView: View {
    let event: Agenda.Event, done: (Bool) -> Void
    var body: some View {
        VStack(spacing: 18) {
            Text(event.title).font(.system(size: 52, weight: .semibold)).multilineTextAlignment(.center).lineLimit(3)
            Text(event.start, style: .time).font(.system(size: 24)).foregroundStyle(Look.dim)
            HStack(spacing: 12) {
                if event.join != nil {
                    Button {
                        done(true)
                    } label: {
                        Text("Join").font(.system(size: 18, weight: .semibold)).frame(width: 160, height: 52).background(
                            Capsule().fill(Look.accent)
                        ).contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
                Button {
                    done(false)
                } label: {
                    Text("Dismiss").font(.system(size: 18, weight: .semibold)).frame(width: 160, height: 52).background(
                        Capsule().fill(Look.raised)
                    ).contentShape(Capsule())
                }.buttonStyle(.plain)
            }
            .padding(.top, 14)
        }
        .padding(60).foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.9)).onExitCommand
        { done(false) }
    }
}
