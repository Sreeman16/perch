import SwiftUI

/// Mouse: moving windows from anywhere, and smooth scrolling.
@MainActor
final class Pointer {
    static let shared = Pointer()
    /// Apps that get the wheel exactly as it is.
    static let plain = Saved("scroll-plain", [String]())
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var window: AXUIElement?
    private var resizing = false
    private var origin = CGPoint.zero, frame = CGRect.zero, lastMove = 0.0
    private var glide = Glide(), clock: Timer?

    func update() {
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
            CFMachPortInvalidate(t)
            tap = nil
            source = nil
        }
        clock?.invalidate()
        clock = nil
        glide = Glide(far: Prefs.scrollReach, ease: Prefs.scrollEase)
        guard Access.accessibility, Prefs.dragAnywhere || Prefs.smoothScroll else { return }
        var mask: UInt64 = 0
        if Prefs.dragAnywhere {
            for t: CGEventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp] {
                mask |= 1 << t.rawValue
            }
        }
        if Prefs.smoothScroll { mask |= 1 << CGEventType.scrollWheel.rawValue }
        tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, e, _ in
                MainActor.assumeIsolated { Pointer.shared.handle(type, e) } ? nil : Unmanaged.passUnretained(e)
            }, userInfo: nil)
        guard let t = tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }
    private func handle(_ t: CGEventType, _ e: CGEvent) -> Bool {
        if t == .tapDisabledByTimeout || t == .tapDisabledByUserInput {
            if let p = tap { CGEvent.tapEnable(tap: p, enable: true) }
            return false
        }
        if e.getIntegerValueField(.eventSourceUserData) == Keys.mine { return false }
        switch t {
        case .scrollWheel: return scroll(e)
        case .leftMouseDown, .rightMouseDown:
            guard e.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == [.maskControl, .maskAlternate],
                let w = Self.window(at: e.location),
                let p = WindowMover.value(w, kAXPositionAttribute, .cgPoint, CGPoint.zero),
                let s = WindowMover.value(w, kAXSizeAttribute, .cgSize, CGSize.zero)
            else { return false }
            window = w
            resizing = t == .rightMouseDown
            origin = e.location
            frame = CGRect(origin: p, size: s)
            return true
        case .leftMouseDragged, .rightMouseDragged:
            guard let w = window else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastMove > 1.0 / 90 {
                lastMove = now
                move(w, e.location)
            }
            return true
        case .leftMouseUp, .rightMouseUp:
            guard let w = window else { return false }
            move(w, e.location)
            window = nil
            return true
        default: return false
        }
    }
    private func move(_ w: AXUIElement, _ at: CGPoint) {
        let dx = at.x - origin.x
        let dy = at.y - origin.y
        if resizing {
            var s = CGSize(width: max(120, frame.width + dx), height: max(80, frame.height + dy))
            if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
        } else {
            var p = CGPoint(x: frame.minX + dx, y: frame.minY + dy)
            if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
        }
    }
    private static func window(at p: CGPoint) -> AXUIElement? {
        let all = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(all, 0.25)
        var e: AXUIElement?
        guard AXUIElementCopyElementAtPosition(all, Float(p.x), Float(p.y), &e) == .success, let e else { return nil }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
        return role as? String == kAXWindowRole ? e : WindowMover.element(e, kAXWindowAttribute)
    }

    /// Only notched mouse wheels; trackpads are smooth already.
    private func scroll(_ e: CGEvent) -> Bool {
        guard e.getIntegerValueField(.scrollWheelEventIsContinuous) == 0, e.flags.intersection([.maskCommand, .maskControl]).isEmpty,
            !Self.plain.value.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        else { return false }
        glide.push(y: e.getDoubleValueField(.scrollWheelEventPointDeltaAxis1), x: e.getDoubleValueField(.scrollWheelEventPointDeltaAxis2))
        if clock == nil {
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in MainActor.assumeIsolated { Pointer.shared.step() } }
            RunLoop.main.add(t, forMode: .common)
            clock = t
        }
        return true
    }
    private func step() {
        guard let (y, x) = glide.next() else {
            clock?.invalidate()
            clock = nil
            return
        }
        guard y != 0 || x != 0,
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)
        else { return }
        e.setIntegerValueField(.eventSourceUserData, value: Keys.mine)
        e.post(tap: .cgSessionEventTap)
    }
}

/// Spreads one step of the wheel over many small ones that add up to the same distance.
struct Glide {
    /// A plain wheel step is short once it is measured in pixels.
    static let reach = 3.0
    var far = Glide.reach, ease = 0.14
    private var y = 0.0, x = 0.0, restY = 0.0, restX = 0.0
    init(far: Double = Glide.reach, ease: Double = 0.14) {
        self.far = far
        self.ease = ease
    }
    mutating func push(y dy: Double, x dx: Double) {
        if dy * y < 0 {
            y = 0
            restY = 0
        }
        if dx * x < 0 {
            x = 0
            restX = 0
        }  // turning round stops at once
        y += dy * far
        x += dx * far
    }
    mutating func next() -> (Int, Int)? {
        guard abs(y) >= 0.5 || abs(x) >= 0.5 else { return nil }
        func take(_ v: inout Double, _ rest: inout Double) -> Int {
            let s = abs(v) < 1.5 ? v : v * ease
            v -= s
            rest += s
            let whole = rest.rounded(.towardZero)
            rest -= whole
            return Int(whole)
        }
        return (take(&y, &restY), take(&x, &restX))
    }
}
