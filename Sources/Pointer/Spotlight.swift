import SwiftUI

/// Darkens everything except the area around the pointer.
@MainActor
final class Spotlight {
    static let shared = Spotlight()
    private var windows: [(NSPanel, CAShapeLayer)] = [], monitors: [Any] = []
    var on: Bool { !windows.isEmpty }
    func toggle() {
        if on {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            windows.forEach { $0.0.orderOut(nil) }
            windows = []
            return
        }
        for s in NSScreen.screens {
            let p = IslandPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .screenSaver
            p.ignoresMouseEvents = true
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let v = NSView(frame: NSRect(origin: .zero, size: s.frame.size))
            let l = CAShapeLayer()
            v.wantsLayer = true
            l.frame = v.bounds
            l.fillRule = .evenOdd
            l.fillColor = NSColor(white: 0, alpha: 0.6).cgColor
            v.layer?.addSublayer(l)
            p.contentView = v
            p.orderFrontRegardless()
            windows.append((p, l))
        }
        let m: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: m) { _ in MainActor.assumeIsolated { Spotlight.shared.move() } },
            NSEvent.addLocalMonitorForEvents(matching: m) { e in
                MainActor.assumeIsolated { Spotlight.shared.move() }
                return e
            },
        ].compactMap { $0 }
        move()
        Islands.shared.show(Toast(symbol: "light.beacon.max", title: "Spotlight is on", detail: "Press Esc to turn it off"), for: 2.5)
    }
    private func move() {
        let at = NSEvent.mouseLocation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (p, l) in windows {
            let c = CGMutablePath()
            c.addRect(l.bounds)
            c.addEllipse(in: CGRect(x: at.x - p.frame.minX - 110, y: at.y - p.frame.minY - 110, width: 220, height: 220))
            l.path = c
        }
    }
}
