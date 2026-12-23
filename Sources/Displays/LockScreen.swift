import SwiftUI

/// Weather, battery, the timer and music on the lock screen.
/// macOS has no public way to do this, so it uses a private one and does nothing if that is missing.
@MainActor
final class LockScreen {
    static let shared = LockScreen()
    private var tokens: [NSObjectProtocol] = []
    private var panel: IslandPanel?
    private var space: Int32 = 0

    private static func f<T>(_ n: String, _ t: T.Type) -> T? {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW), let s = dlsym(h, n) else {
            return nil
        }
        return unsafeBitCast(s, to: t)
    }
    static var supported: Bool {
        ["SLSMainConnectionID", "SLSSpaceCreate", "SLSSpaceSetAbsoluteLevel", "SLSShowSpaces", "SLSSpaceAddWindowsAndRemoveFromSpaces"]
            .allSatisfy { f($0, UnsafeRawPointer.self) != nil }
    }

    func update() {
        tokens.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        tokens = []
        hide()
        if Prefs.lockSounds {
            for (n, s) in [("com.apple.screenIsLocked", "Tink"), ("com.apple.screenIsUnlocked", "Pop")] {
                tokens.append(
                    DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: .main) { _ in
                        NSSound(named: s)?.play()
                    })
            }
        }
        guard Prefs.lockWidgets, Self.supported else { return }
        for (n, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            tokens.append(
                DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { on ? LockScreen.shared.show() : LockScreen.shared.hide() }
                })
        }
    }
    static func make(_ s: NSScreen) -> IslandPanel {
        let v = FirstMouseHosting(
            rootView: LockView(media: Hub.shared.media, timer: Hub.shared.timer, weather: Hub.shared.weather, battery: Hub.shared.battery))
        let z = NSSize(width: 420, height: 150)
        let p = IslandPanel(
            contentRect: NSRect(x: s.frame.midX - z.width / 2, y: s.frame.minY + s.frame.height * 0.24, width: z.width, height: z.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.canBecomeVisibleWithoutLogin = true
        p.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        p.contentView = v
        return p
    }
    private func show() {
        hide()
        guard let s = NSScreen.screens.first, let main = Self.f("SLSMainConnectionID", (@convention(c) () -> Int32).self) else { return }
        Hub.shared.weather.refresh()
        let p = Self.make(s)
        panel = p
        p.orderFrontRegardless()
        let c = main()
        if space == 0 {
            space = Self.f("SLSSpaceCreate", (@convention(c) (Int32, Int32, Int32) -> Int32).self)?(c, 1, 0) ?? 0
            _ = Self.f("SLSSpaceSetAbsoluteLevel", (@convention(c) (Int32, Int32, Int32) -> Int32).self)?(c, space, 400)  // above the lock screen's own window
            _ = Self.f("SLSShowSpaces", (@convention(c) (Int32, CFArray) -> Int32).self)?(c, [space] as CFArray)
        }
        _ = Self.f("SLSSpaceAddWindowsAndRemoveFromSpaces", (@convention(c) (Int32, Int32, CFArray, Int32) -> Int32).self)?(
            c, space, [p.windowNumber] as CFArray, 7)
    }
    private func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

struct LockView: View {
    @ObservedObject var media: Media
    @ObservedObject var timer: Countdown
    @ObservedObject var weather: Weather
    @ObservedObject var battery: Battery
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if let n = weather.now { chip("\(n.temp)°", n.place) }
                if let p = battery.percent { chip("\(p)%", "Battery") }
                if timer.active { TimelineView(.periodic(from: .now, by: 1)) { t in chip(clock(timer.remaining(at: t.date)), "Timer") } }
            }
            if let t = media.track {
                HStack(spacing: 12) {
                    if let a = media.art {
                        Image(nsImage: a).resizable().aspectRatio(contentMode: .fill).frame(width: 44, height: 44).clipShape(
                            RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(t.artist).font(.system(size: 12)).opacity(0.7).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Transport(media: media, size: 14)
                }
                .padding(.horizontal, 12).frame(height: 66).background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.black.opacity(0.45)))
            }
        }
        .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
    private func chip(_ v: String, _ l: String) -> some View {
        VStack(spacing: 1) {
            Text(v).font(.system(size: 17, weight: .semibold)).monospacedDigit()
            Text(l).font(.system(size: 12)).opacity(0.7).lineLimit(1)
        }
        .padding(.horizontal, 12).frame(minWidth: 104).frame(height: 60).background(
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.black.opacity(0.45)))
    }
}
