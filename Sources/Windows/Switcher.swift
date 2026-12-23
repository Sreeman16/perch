import SwiftUI

@MainActor
final class Switcher: ObservableObject {
    static let shared = Switcher()
    struct Item: Identifiable { let id: Int, title: String, app: NSRunningApplication, window: AXUIElement }
    @Published private(set) var items: [Item] = []
    @Published var picked = 0
    private var panel: IslandPanel?
    private var timer: Timer?

    /// Called for each press of ⌥Tab.
    func advance() {
        if panel?.isVisible == true {
            if !items.isEmpty { picked = (picked + 1) % items.count }
            return
        }
        guard Access.need(accessibilityFor: "Switching windows") else { return }
        items = Self.windows()
        guard !items.isEmpty else { return }
        picked = items.count > 1 ? 1 : 0
        let p =
            panel
            ?? {
                let p = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isOpaque = false
                p.backgroundColor = .clear
                p.level = .popUpMenu
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.hidesOnDeactivate = false
                p.isReleasedWhenClosed = false
                p.appearance = NSAppearance(named: .darkAqua)
                p.contentView = FirstMouseHosting(rootView: SwitcherView(model: self))
                return p
            }()
        panel = p
        let s = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.screens[0]).visibleFrame
        let h = CGFloat(min(items.count, 12)) * 40 + 16
        p.setFrame(NSRect(x: s.midX - 240, y: s.midY - h / 2, width: 480, height: h), display: true)
        p.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if !NSEvent.modifierFlags.contains(.option) { self?.choose() } }
        }
    }
    var visible: Bool { panel?.isVisible == true }
    func cancel() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
    }
    func choose() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        guard items.indices.contains(picked) else { return }
        let i = items[picked]
        AXUIElementSetAttributeValue(i.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(i.window, kAXRaiseAction as CFString)
        i.app.activate()
    }
    /// Front to back, using the window server's order of apps.
    private static func windows() -> [Item] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var order: [pid_t] = []
        for w in list where w["kCGWindowLayer"] as? Int == 0 {
            if let p = w["kCGWindowOwnerPID"] as? pid_t, !order.contains(p) { order.append(p) }
        }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var out: [Item] = []
        for a in apps.sorted(by: {
            (order.firstIndex(of: $0.processIdentifier) ?? 999) < (order.firstIndex(of: $1.processIdentifier) ?? 999)
        }) {
            let e = AXUIElementCreateApplication(a.processIdentifier)
            AXUIElementSetMessagingTimeout(e, 0.25)
            var r: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXWindowsAttribute as CFString, &r) == .success, let ws = r as? [AXUIElement] else {
                continue
            }
            for w in ws {
                var t: CFTypeRef?
                AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
                let title = t as? String ?? ""
                if !title.isEmpty { out.append(Item(id: out.count, title: title, app: a, window: w)) }
            }
        }
        return Array(out.prefix(12))
    }
}

struct SwitcherView: View {
    @ObservedObject var model: Switcher
    var body: some View {
        VStack(spacing: 0) {
            ForEach(model.items) { i in
                HStack(spacing: 12) {
                    if let c = i.app.icon { Image(nsImage: c).resizable().frame(width: 24, height: 24) }
                    Text(i.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(i.app.localizedName ?? "").font(.system(size: 12)).foregroundStyle(i.id == model.picked ? .white : Look.dim)
                }
                .padding(.horizontal, 12).frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(i.id == model.picked ? Look.accent : .clear))
                .contentShape(Rectangle()).onTapGesture {
                    model.picked = i.id
                    model.choose()
                }
            }
        }
        .padding(8).foregroundStyle(.white)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Look.card))
    }
}
