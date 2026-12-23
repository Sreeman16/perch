import CoreWLAN
import SwiftUI

private func symbol<T>(_ framework: String, _ name: String, _ t: T.Type) -> T? {
    guard let h = dlopen("/System/Library/PrivateFrameworks/\(framework).framework/\(framework)", RTLD_NOW), let s = dlsym(h, name) else {
        return nil
    }
    return unsafeBitCast(s, to: t)
}

/// Things Control Center does. Some have no public interface; each one checks that it exists first.
@MainActor
enum Switches {
    static var dark: Bool {
        get { symbol("SkyLight", "SLSGetAppearanceThemeLegacy", (@convention(c) () -> Bool).self)?() ?? false }
        set { symbol("SkyLight", "SLSSetAppearanceThemeLegacy", (@convention(c) (Bool) -> Void).self)?(newValue) }
    }
    static var wifi: Bool {
        get { CWWiFiClient.shared().interface()?.powerOn() ?? false }
        set { do { try CWWiFiClient.shared().interface()?.setPower(newValue) } catch { NSSound.beep() } }
    }
    private static let blue: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        return (NSClassFromString("CBBlueLightClient") as? NSObject.Type)?.init()
    }()
    private(set) static var nightShift = false
    static func toggleNightShift() {
        let sel = NSSelectorFromString("setEnabled:")
        guard let b = blue, b.responds(to: sel), let m = b.method(for: sel) else { return NSSound.beep() }
        nightShift.toggle()
        _ = unsafeBitCast(m, to: (@convention(c) (NSObject, Selector, Bool) -> Bool).self)(b, sel, nightShift)
    }
    static func lock() { _ = symbol("login", "SACLockScreenImmediate", (@convention(c) () -> Int32).self)?() }
    static func displayOff() { Task { await Shell.run("/usr/bin/pmset", ["displaysleepnow"]) } }

    static func brightness(_ id: CGDirectDisplayID) -> Float? {
        var v: Float = 0
        return symbol(
            "DisplayServices", "DisplayServicesGetBrightness", (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)?(
                id, &v) == 0 ? v : nil
    }
    static func setBrightness(_ v: Float, _ id: CGDirectDisplayID) {
        _ = symbol("DisplayServices", "DisplayServicesSetBrightness", (@convention(c) (UInt32, Float) -> Int32).self)?(
            id, min(max(v, 0), 1))
    }
    static var builtIn: CGDirectDisplayID? {
        NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }.first {
            CGDisplayIsBuiltin($0) != 0
        }
    }
}

struct QuickTab: View {
    let act: (IslandController.Act) -> Void
    @ObservedObject private var sound = Hub.shared.sound
    @ObservedObject private var awake = Hub.shared.awake
    @ObservedObject private var capture = Capture.shared
    @ObservedObject private var keys = Keys.shared
    @ObservedObject private var lid = Lid.shared
    @AppStorage("hideNotch") private var hideNotch = false
    @AppStorage("pet") private var pet = false
    @AppStorage("ripples") private var ripples = false
    @State private var dark = Switches.dark
    @State private var wifi = Switches.wifi
    @State private var night = Switches.nightShift
    @State private var light = Switches.builtIn.flatMap(Switches.brightness).map(Double.init)

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                slider(sound.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", "Volume", Double(sound.muted ? 0 : sound.volume)) {
                    sound.setVolume(Float($0))
                }
                if let l = light {
                    slider("sun.max.fill", "Brightness", l) { v in
                        light = v
                        if let d = Switches.builtIn { Switches.setBrightness(Float(v), d) }
                    }
                }
            }
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    tile("wifi", "Wi-Fi", wifi) {
                        Switches.wifi = !wifi
                        wifi = Switches.wifi
                    }
                    tile("circle.lefthalf.filled", "Dark Mode", dark) {
                        Switches.dark = !dark
                        dark.toggle()
                    }
                    tile("moon.fill", "Night Shift", night) {
                        Switches.toggleNightShift()
                        night = Switches.nightShift
                    }
                    tile(
                        awake.on ? "cup.and.saucer.fill" : "cup.and.saucer",
                        awake.until.map { "Until " + $0.formatted(date: .omitted, time: .shortened) } ?? "Keep Awake", awake.on
                    ) { awake.toggle() }
                    .contextMenu {
                        ForEach([30, 60, 120, 240, 480], id: \.self) { m in
                            Button(m < 60 ? "For 30 Minutes" : m == 60 ? "For 1 Hour" : "For \(m / 60) Hours") {
                                awake.start(minutes: Double(m))
                            }
                        }
                    }
                    tile(sound.micMuted ? "mic.slash.fill" : "mic.fill", sound.micMuted ? "Mic Muted" : "Microphone", sound.micMuted) {
                        if !sound.toggleMic() { NSSound.beep() }
                    }
                    tile("camera.viewfinder", "Screenshot") { Capture.shared.screenshot() }
                    tile(
                        capture.recording == nil ? "record.circle" : "stop.circle.fill", capture.recording == nil ? "Record" : "Stop",
                        capture.recording != nil
                    ) { Capture.shared.record() }
                    tile("text.viewfinder", "Copy Text") { Capture.shared.text() }
                    tile("qrcode.viewfinder", "Scan Code") { Capture.shared.code() }
                    tile("eyedropper", "Pick Color") { Capture.shared.color() }
                    tile("rectangle.topthird.inset.filled", "Hide Notch", hideNotch) {
                        hideNotch.toggle()
                        NotchHider.shared.update()
                    }
                    tile("keyboard", keys.cleaning == nil ? "Clean Keys" : "Unlock Keys", keys.cleaning != nil) {
                        keys.cleaning == nil ? keys.clean() : keys.stopCleaning()
                    }
                    tile("display", "Display Off") { Switches.displayOff() }
                    tile("lock.fill", "Lock") {
                        act(.close)
                        Switches.lock()
                    }
                    tile("arrow.up.and.down.text.horizontal", "Long Shot") { LongShot.shared.start() }
                    tile("slider.horizontal.3", "App Volume") { act(.tab(.mixer)) }
                    tile("bird.fill", "Pet", pet) {
                        pet.toggle()
                        Pet.shared.update()
                    }
                    tile("gearshape.fill", "Settings") {
                        act(.close)
                        SettingsWindow.show()
                    }
                    tile("plus.magnifyingglass", "Magnifier") {
                        act(.close)
                        Magnifier.shared.toggle()
                    }
                    tile("sun.max.fill", "Displays") { act(.tab(.displays)) }
                    tile("waveform", "Name Song") {
                        act(.close)
                        SongFinder.shared.find()
                    }
                    tile("laptopcomputer", "Lid Awake", lid.on) { lid.toggle() }
                    tile("water.waves", "Click Rings", ripples) {
                        ripples.toggle()
                        Ripples.shared.update()
                    }
                    tile("light.beacon.max", "Spotlight") {
                        act(.close)
                        Spotlight.shared.toggle()
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
    private func tile(_ s: String, _ l: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View {
        Tile(symbol: s, label: l, on: on, height: 66, action: f)
    }
    private func slider(_ s: String, _ l: String, _ v: Double, _ f: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: s).font(.system(size: 13)).frame(width: 20)
            Track(value: v) { x, _ in f(x) }.accessibilityLabel(l)
        }
        .padding(.horizontal, 14).frame(height: 42).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card))
    }
}
