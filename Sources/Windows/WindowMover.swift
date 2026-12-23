import SwiftUI

struct WindowsTab: View {
    let act: (IslandController.Act) -> Void
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
            ForEach(Snap.allCases, id: \.self) { z in
                Button {
                    act(.close)
                    WindowMover.shared.snap(z)
                } label: {
                    VStack(spacing: 7) {
                        SnapIcon(zone: z).frame(width: 46, height: 30)
                        Text(z.label).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(maxWidth: .infinity).frame(height: 78).background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card)
                    ).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct SnapIcon: View {
    let zone: Snap
    var on = false
    var body: some View {
        GeometryReader { g in
            let u = zone.unit
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5).fill(on ? Look.accent.opacity(0.35) : Look.raised)
                RoundedRectangle(cornerRadius: 3).fill(on ? Look.accent : .white).frame(
                    width: g.size.width * u.width - 4, height: g.size.height * u.height - 4
                ).offset(x: g.size.width * u.minX + 2, y: g.size.height * u.minY + 2)
            }
        }.accessibilityHidden(true)
    }
}

/// The row of places under the notch while a window is being dragged.
struct SnapView: View {
    @ObservedObject var island: Island
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Snap.zones, id: \.self) { z in
                SnapIcon(zone: z, on: island.zone == z).frame(width: 52, height: 34).frame(width: Island.zoneWidth)
            }
        }
        .frame(height: 70).padding(.top, island.notch.height)
    }
}

/// Places a window can go.
enum Snap: String, CaseIterable {
    case left, topLeft, bottomLeft, full, center, topRight, bottomRight, right
    case leftThird, middleThird, rightThird, leftTwoThirds, rightTwoThirds
    /// The ones shown under the notch while dragging a window.
    static let zones: [Snap] = [.left, .topLeft, .bottomLeft, .full, .bottomRight, .topRight, .right]
    var label: String {
        [
            "left": "Left Half", "topLeft": "Top Left", "bottomLeft": "Bottom Left", "full": "Fill Screen", "center": "Center",
            "topRight": "Top Right", "bottomRight": "Bottom Right", "right": "Right Half",
            "leftThird": "Left Third", "middleThird": "Middle Third", "rightThird": "Right Third", "leftTwoThirds": "Left Two Thirds",
            "rightTwoThirds": "Right Two Thirds",
        ][rawValue]!
    }
    /// x, y (from the top), width and height as shares of the screen.
    var unit: CGRect {
        let t = 1.0 / 3
        switch self {
        case .left: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .right: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .full: return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .center: return CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8)
        case .leftThird: return CGRect(x: 0, y: 0, width: t, height: 1)
        case .middleThird: return CGRect(x: t, y: 0, width: t, height: 1)
        case .rightThird: return CGRect(x: 2 * t, y: 0, width: t, height: 1)
        case .leftTwoThirds: return CGRect(x: 0, y: 0, width: 2 * t, height: 1)
        case .rightTwoThirds: return CGRect(x: t, y: 0, width: 2 * t, height: 1)
        }
    }
    /// `area` is a screen's usable part in AppKit coordinates. The result is measured from the top of the main display, as Accessibility wants.
    func frame(in area: NSRect, mainHeight: CGFloat) -> CGRect {
        let u = unit
        return CGRect(
            x: area.minX + area.width * u.minX, y: mainHeight - area.maxY + area.height * u.minY, width: area.width * u.width,
            height: area.height * u.height
        ).integral
    }
}

/// Moves other apps' windows. Needs Accessibility.
@MainActor
final class WindowMover {
    static let shared = WindowMover()
    private var monitor: Any?
    private var dragged: AXUIElement?
    private var origin: CGPoint?
    private var target: IslandController?

    static func value<T: BitwiseCopyable>(_ e: AXUIElement, _ k: String, _ t: AXValueType, _ start: T) -> T? {
        var r: CFTypeRef?
        var v = start
        guard AXUIElementCopyAttributeValue(e, k as CFString, &r) == .success, let r, CFGetTypeID(r) == AXValueGetTypeID() else {
            return nil
        }
        return AXValueGetValue(r as! AXValue, t, &v) ? v : nil
    }
    static func element(_ e: AXUIElement, _ k: String) -> AXUIElement? {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, k as CFString, &r) == .success, let r, CFGetTypeID(r) == AXUIElementGetTypeID() else {
            return nil
        }
        return (r as! AXUIElement)
    }
    static func front() -> AXUIElement? {
        guard let a = NSWorkspace.shared.frontmostApplication, a.processIdentifier != getpid() else { return nil }
        let e = AXUIElementCreateApplication(a.processIdentifier)
        AXUIElementSetMessagingTimeout(e, 0.5)
        return element(e, kAXFocusedWindowAttribute)
    }
    static func place(_ w: AXUIElement, _ r: CGRect) {
        var p = r.origin
        var s = r.size
        guard let pv = AXValueCreate(.cgPoint, &p), let sv = AXValueCreate(.cgSize, &s) else { return }
        // Size first, or a window coming from a larger display can be refused its new place.
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
    }
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Moves the window in front, on the display it is mostly on.
    func snap(_ s: Snap) {
        guard Access.need(accessibilityFor: "Moving windows"), let w = Self.front(),
            let p = Self.value(w, kAXPositionAttribute, .cgPoint, CGPoint.zero),
            let z = Self.value(w, kAXSizeAttribute, .cgSize, CGSize.zero)
        else { return }
        let r = NSRect(x: p.x, y: Self.mainHeight - p.y - z.height, width: z.width, height: z.height)
        func shared(_ a: NSScreen) -> CGFloat {
            let i = a.frame.intersection(r)
            return i.isNull ? 0 : i.width * i.height
        }
        guard let screen = NSScreen.screens.max(by: { shared($0) < shared($1) }) else { return }
        Self.place(w, s.frame(in: screen.visibleFrame, mainHeight: Self.mainHeight))
    }

    /// Watches for a window being dragged to the notch.
    func update() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        guard Prefs.snapToNotch else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
            let type = e.type
            MainActor.assumeIsolated { self?.mouse(type) }
        }
    }
    private func mouse(_ t: NSEvent.EventType) {
        let m = NSEvent.mouseLocation
        switch t {
        case .leftMouseDown:
            dragged = nil
            origin = nil
        case .leftMouseDragged:
            if let c = target {
                if !c.snapArea.insetBy(dx: -30, dy: -40).contains(m) {
                    c.endSnap()
                    target = nil
                } else {
                    c.aimSnap(m)
                }
                return
            }
            guard let c = Islands.shared.all.first(where: { $0.nearNotch(m) }), Access.accessibility else {
                // Remember where the window was, so a drag that isn't moving a window is ignored.
                if dragged == nil, Access.accessibility, let w = Self.front() {
                    dragged = w
                    origin = Self.value(w, kAXPositionAttribute, .cgPoint, CGPoint.zero)
                }
                return
            }
            if let w = dragged, let o = origin, let now = Self.value(w, kAXPositionAttribute, .cgPoint, CGPoint.zero),
                abs(now.x - o.x) + abs(now.y - o.y) > 4
            {
                target = c
                c.beginSnap()
            }
        case .leftMouseUp:
            if let c = target, let w = dragged {
                let zone = c.island.zone
                let area = c.visible
                c.endSnap()
                // The app finishes its own drag first.
                if let zone {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        MainActor.assumeIsolated { Self.place(w, zone.frame(in: area, mainHeight: Self.mainHeight)) }
                    }
                }
            }
            target = nil
            dragged = nil
            origin = nil
        default: break
        }
    }
}
