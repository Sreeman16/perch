import SwiftUI

/// A ring of apps around the pointer.
@MainActor
final class Wheel {
    static let shared = Wheel()
    private var panel: IslandPanel?
    private var outside: Any?
    static let side: CGFloat = 300
    var on: Bool { panel != nil }
    func toggle() {
        if panel != nil { return close() }
        if Hub.shared.launcher.value.isEmpty { Hub.shared.launcher.value = LauncherTab.fromDock() }
        let apps = Array(Hub.shared.launcher.value.prefix(8))
        guard !apps.isEmpty else { return NSSound.beep() }
        let m = NSEvent.mouseLocation
        let s = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.screens[0]).frame
        let z = Self.side
        let p = IslandPanel(
            contentRect: NSRect(
                x: min(max(m.x - z / 2, s.minX), s.maxX - z), y: min(max(m.y - z / 2, s.minY), s.maxY - z), width: z, height: z),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .popUpMenu
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.contentView = FirstMouseHosting(
            rootView: WheelView(apps: apps) { [weak self] a in
                self?.close()
                if let a { NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: a), configuration: .init()) }
            })
        p.orderFrontRegardless()
        p.makeKey()
        panel = p
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { Wheel.shared.close() }
        }
    }
    func close() {
        panel?.orderOut(nil)
        panel = nil
        if let o = outside {
            NSEvent.removeMonitor(o)
            outside = nil
        }
    }
}

struct WheelView: View {
    let apps: [String], pick: (String?) -> Void
    @State private var over: String?
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.92))
            ForEach(Array(apps.enumerated()), id: \.element) { i, a in
                let t = Double(i) / Double(apps.count) * 2 * .pi - .pi / 2
                Button {
                    pick(a)
                } label: {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: a)).resizable().frame(width: 52, height: 52).scaleEffect(
                        over == a ? 1.15 : 1
                    ).animation(.easeOut(duration: 0.12), value: over)
                }
                .buttonStyle(.plain).onHover { over = $0 ? a : over == a ? nil : over }.accessibilityLabel(Self.name(a))
                .offset(x: cos(t) * 104, y: sin(t) * 104)
            }
            Text(over.map(Self.name) ?? "Open an app").font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center).frame(
                width: 110
            ).foregroundStyle(.white)
        }
        .onExitCommand { pick(nil) }
    }
    private static func name(_ p: String) -> String { ((p as NSString).lastPathComponent as NSString).deletingPathExtension }
}
