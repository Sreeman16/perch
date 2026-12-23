import QuartzCore
import SwiftUI

/// One finger that lands on the left or right edge and moves up or down.
struct EdgeSlide {
    enum Side { case left, right }
    static let zone: Float = 0.035
    private var fingers = 0, side: Side?, start: (x: Float, y: Float) = (0, 0), y: Float = 0
    private(set) var active: Side?
    /// Returns how far the finger moved, as a share of the trackpad's height.
    mutating func add(_ n: Int, _ x: Float, _ at: Float) -> (Side, Float)? {
        defer { fingers = n }
        guard n == 1 else {
            side = nil
            active = nil
            return nil
        }
        if fingers == 0 {
            side = x < Self.zone ? .left : x > 1 - Self.zone ? .right : nil
            start = (x, at)
            y = at
            active = nil
            return nil
        }
        guard let s = side else { return nil }
        if active == nil {
            if abs(x - start.x) > 0.06 {
                side = nil
                return nil
            }  // moving across, so it's an ordinary swipe
            guard abs(at - start.y) > 0.04 else { return nil }
            active = s
            y = at
            return nil
        }
        let d = at - y
        y = at
        return (s, d)
    }
}

@MainActor
final class Edges {
    static let shared = Edges()
    /// Set while Settings is trying the edges, so nothing really changes.
    var trial: ((EdgeSlide.Side, Float) -> Void)?
    private var devices: CFArray?, slide = EdgeSlide(), wake: NSObjectProtocol?, held = false, notch = 0
    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private static func f<T>(_ n: String, _ t: T.Type) -> T? {
        guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
            let s = dlsym(h, n)
        else { return nil }
        return unsafeBitCast(s, to: t)
    }
    static var supported: Bool { f("MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>).self) != nil }
    private static let callback: Callback = { _, p, n, _, _ in
        var x: Float = 0
        var y: Float = 0
        if n > 0, let p {
            x = p.load(fromByteOffset: 32, as: Float.self)
            y = p.load(fromByteOffset: 36, as: Float.self)
        }
        let c = Int(n)
        let a = x
        let b = y
        DispatchQueue.main.async { MainActor.assumeIsolated { Edges.shared.touch(c, a, b) } }
        return 0
    }
    func update() {
        stop()
        guard Prefs.edgeSliders || trial != nil,
            let list = Self.f("MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>).self)?().takeRetainedValue(),
            let add = Self.f("MTRegisterContactFrameCallback", (@convention(c) (UnsafeRawPointer, Callback) -> Void).self),
            let start = Self.f("MTDeviceStart", (@convention(c) (UnsafeRawPointer, Int32) -> Void).self)
        else { return }
        devices = list
        for i in 0..<CFArrayGetCount(list) {
            let d = CFArrayGetValueAtIndex(list, i)!
            add(d, Self.callback)
            start(d, 0)
        }
        // The trackpad stops reporting after sleep.
        if wake == nil {
            wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
                _ in DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { Edges.shared.update() } }
            }
        }
    }
    func stop() {
        if let l = devices,
            let off = Self.f("MTUnregisterContactFrameCallback", (@convention(c) (UnsafeRawPointer, Callback) -> Void).self),
            let end = Self.f("MTDeviceStop", (@convention(c) (UnsafeRawPointer) -> Void).self)
        {
            for i in 0..<CFArrayGetCount(l) {
                let d = CFArrayGetValueAtIndex(l, i)!
                off(d, Self.callback)
                end(d)
            }
        }
        devices = nil
        slide = EdgeSlide()
        hold(false)
    }
    private func hold(_ on: Bool) {
        if on != held {
            held = on
            CGAssociateMouseAndMouseCursorPosition(on ? 0 : 1)
        }
    }  // the pointer stays put while sliding
    func touch(_ n: Int, _ x: Float, _ y: Float) {
        let m = slide.add(n, x, y)
        hold(slide.active != nil)
        guard let (side, d) = m, d != 0 else { return }
        if let t = trial { return t(side, d) }
        let level: Float
        if side == .right {
            let s = Hub.shared.sound
            guard s.adjustable else { return }
            level = min(max(s.volume + d * 1.2, 0), 1)
            s.setVolume(level)
            s.announce()
        } else {
            guard let l = Monitors.nudge(d * 1.2) else { return }
            level = l
        }
        if Int(level * 16) != notch {
            notch = Int(level * 16)
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }
}
