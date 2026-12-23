import CoreMediaIO
import SwiftUI

/// A ring that spreads from each click, for demos.
@MainActor
final class Ripples {
    static let shared = Ripples()
    private var monitor: Any?
    func update() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        guard Prefs.ripples else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { Ripples.shared.ring() }
        }
    }
    private func ring() {
        let p = NSEvent.mouseLocation
        let r: CGFloat = 28
        let w = IslandPanel(
            contentRect: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .screenSaver
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: r * 2, height: r * 2))
        v.wantsLayer = true
        w.contentView = v
        let l = CAShapeLayer()
        l.frame = v.bounds
        l.path = CGPath(ellipseIn: v.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        l.fillColor = nil
        l.strokeColor = NSColor.systemRed.cgColor
        l.lineWidth = 2.5
        l.opacity = 0
        v.layer?.addSublayer(l)
        w.orderFrontRegardless()
        let s = CABasicAnimation(keyPath: "transform.scale")
        s.fromValue = 0.2
        s.toValue = 1
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 0.9
        o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [s, o]
        g.duration = 0.4
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        l.add(g, forKey: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { w.orderOut(nil) }
    }
}
