import SwiftUI

/// A soft ring and a trail that follow the pointer, and hiding it when it rests.
@MainActor
final class Follow {
    static let shared = Follow()
    private var monitors: [Any] = [], panels: [(NSRect, IslandPanel, CAShapeLayer, CAShapeLayer)] = [], points: [(NSPoint, Double)] = [],
        clock: Timer?, idle: Timer?, hidden = false
    private static func f<T>(_ n: String, _ t: T.Type) -> T? {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW), let s = dlsym(h, n) else {
            return nil
        }
        return unsafeBitCast(s, to: t)
    }
    func update() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panels.forEach { $0.1.orderOut(nil) }
        panels = []
        points = []
        clock?.invalidate()
        clock = nil
        idle?.invalidate()
        idle = nil
        hide(false)
        let ring = Prefs.halo || Prefs.trail && !Look.calm
        guard ring || Prefs.hidePointer else { return }
        if ring {
            for s in NSScreen.screens {
                let p = IslandPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isOpaque = false
                p.backgroundColor = .clear
                p.level = .screenSaver
                p.ignoresMouseEvents = true
                p.isReleasedWhenClosed = false
                p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
                let v = NSView(frame: NSRect(origin: .zero, size: s.frame.size))
                let h = CAShapeLayer()
                let t = CAShapeLayer()
                v.wantsLayer = true
                h.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
                h.path = CGPath(ellipseIn: h.bounds.insetBy(dx: 2, dy: 2), transform: nil)
                h.fillColor = NSColor(Look.accent).withAlphaComponent(0.18).cgColor
                h.strokeColor = NSColor(Look.accent).withAlphaComponent(0.75).cgColor
                h.lineWidth = 2
                h.isHidden = true
                t.fillColor = nil
                t.strokeColor = NSColor(Look.accent).withAlphaComponent(0.7).cgColor
                t.lineWidth = 4
                t.lineCap = .round
                t.lineJoin = .round
                [h, t].forEach {
                    $0.contentsScale = s.backingScaleFactor
                    v.layer?.addSublayer($0)
                }
                p.contentView = v
                p.orderFrontRegardless()
                panels.append((s.frame, p, h, t))
            }
        }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown, .leftMouseUp]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: kinds) { e in MainActor.assumeIsolated { Follow.shared.moved(e.type) } },
            NSEvent.addLocalMonitorForEvents(matching: kinds) { e in
                MainActor.assumeIsolated { Follow.shared.moved(e.type) }
                return e
            },
        ].compactMap { $0 }
        if Prefs.hidePointer {
            idle = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let s = min(
                        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved),
                        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDragged),
                        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown))
                    Follow.shared.hide(s > 4)
                }
            }
        }
    }
    private func hide(_ on: Bool) {
        guard on != hidden else { return }
        hidden = on
        // macOS normally lets only the app in front hide the pointer.
        if let c = Self.f("SLSMainConnectionID", (@convention(c) () -> Int32).self)?() {
            _ = Self.f("SLSSetConnectionProperty", (@convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32).self)?(
                c, c, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        }
        _ = on ? CGDisplayHideCursor(CGMainDisplayID()) : CGDisplayShowCursor(CGMainDisplayID())
    }
    private func moved(_ t: NSEvent.EventType) {
        hide(false)
        guard !panels.isEmpty else { return }
        let p = NSEvent.mouseLocation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (r, _, h, _) in panels {
            h.isHidden = !Prefs.halo || !r.contains(p)
            h.position = CGPoint(x: p.x - r.minX, y: p.y - r.minY)
        }
        CATransaction.commit()
        if t == .leftMouseDown || t == .leftMouseUp {
            panels.forEach { $0.2.transform = t == .leftMouseDown ? CATransform3DMakeScale(0.78, 0.78, 1) : CATransform3DIdentity }
        }
        guard Prefs.trail, !Look.calm, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        points.append((p, CACurrentMediaTime()))
        if clock == nil {
            clock = Timer(timeInterval: 1 / 60, repeats: true) { _ in MainActor.assumeIsolated { Follow.shared.fade() } }
            RunLoop.main.add(clock!, forMode: .common)
        }
    }
    private func fade() {
        let now = CACurrentMediaTime()
        points.removeAll { now - $0.1 > 0.22 }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (r, _, _, t) in panels {
            let k = CGMutablePath()
            if points.count > 1 { k.addLines(between: points.map { CGPoint(x: $0.0.x - r.minX, y: $0.0.y - r.minY) }) }
            t.path = k
        }
        CATransaction.commit()
        if points.isEmpty {
            clock?.invalidate()
            clock = nil
        }
    }
    func stop() { hide(false) }
}
