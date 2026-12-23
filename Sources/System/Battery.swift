import IOKit
import IOKit.ps
import SwiftUI

/// The charge limit that macOS itself keeps, so it holds even when Perch is closed. Private, but needs no password.
@MainActor
final class Charge: ObservableObject {
    static let shared = Charge()
    @Published private(set) var limit: Int?
    @Published private(set) var choices: [Int] = []
    private let client: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW) != nil,
            let c = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type
        else { return nil }
        let a = c.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject
        let s = NSSelectorFromString("initWithClientName:")
        guard let a, a.responds(to: s) else { return nil }
        return a.perform(s, with: "perch")?.takeUnretainedValue() as? NSObject
    }()
    private typealias Err = AutoreleasingUnsafeMutablePointer<NSError?>
    private func call<T>(_ n: String, _ t: T.Type) -> (T, Selector)? {
        let s = NSSelectorFromString(n)
        guard let c = client, c.responds(to: s), let m = c.method(for: s) else { return nil }
        return (unsafeBitCast(m, to: t), s)
    }

    func refresh() {
        guard let c = client, let (ok, a) = call("isMCLSupported", (@convention(c) (NSObject, Selector) -> Bool).self), ok(c, a),
            let (list, b) = call(
                "availableChargeLimitsWithError:", (@convention(c) (NSObject, Selector, Err?) -> Unmanaged<NSArray>?).self),
            let (get, d) = call("getMCLLimitWithError:", (@convention(c) (NSObject, Selector, Err?) -> UInt8).self)
        else {
            limit = nil
            return
        }
        choices = (list(c, b, nil)?.takeUnretainedValue() as? [NSNumber] ?? []).map(\.intValue).sorted()
        var e: NSError?
        let v = Int(get(c, d, &e))
        limit = e == nil && (50...100).contains(v) ? v : nil
    }
    @discardableResult
    func set(_ v: Int) -> Bool {
        guard choices.contains(v), let c = client,
            let (f, s) = call("setMCLLimit:error:", (@convention(c) (NSObject, Selector, UInt8, Err?) -> Bool).self)
        else { return false }
        var e: NSError?
        let ok = f(c, s, UInt8(v), &e)
        refresh()
        return ok && e == nil && limit == v
    }
}

@MainActor
final class Battery: ObservableObject {
    @Published private(set) var percent: Int?
    @Published private(set) var charging = false
    @Published private(set) var plugged = false
    var onPlug: (Bool) -> Void = { _ in }
    var onLow: (Int) -> Void = { _ in }
    private var warned = 101

    func start() {
        read(tell: false)
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let s = IOPSNotificationCreateRunLoopSource(
            { p in
                MainActor.assumeIsolated { Unmanaged<Battery>.fromOpaque(p!).takeUnretainedValue().read(tell: true) }
            }, me)?.takeRetainedValue()
        {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
        }
    }
    private func read(tell: Bool) {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        for s in IOPSCopyPowerSourcesList(info).takeRetainedValue() as Array {
            guard let d = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any],
                d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            update(
                percent: d[kIOPSCurrentCapacityKey] as? Int ?? 0, charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                plugged: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue, tell: tell)
        }
    }
    func update(percent p: Int, charging c: Bool, plugged g: Bool, tell: Bool) {
        let was = plugged
        percent = p
        charging = c
        plugged = g
        guard tell else { return }
        if g != was { onPlug(g) }
        if g {
            warned = 101
        } else if let step = [10, 20].first(where: { p <= $0 }), step < warned {
            warned = step
            onLow(p)
        }
    }
}
