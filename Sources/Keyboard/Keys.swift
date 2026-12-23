import AVFoundation
import Carbon.HIToolbox
import SwiftUI

/// One place that listens to the keyboard, only while a feature that needs it is on.
/// Typed text stays in memory just long enough to match a snippet, and never while a password field is active.
@MainActor
final class Keys: ObservableObject {
    static let shared = Keys()
    @Published private(set) var cleaning: Date?
    private var tap: CFMachPort?
    var listening: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    private var source: CFRunLoopSource?
    private var typed = ""
    private var quitTimer: DispatchWorkItem?
    private var caps = NSEvent.modifierFlags.contains(.capsLock)
    private let clicks = Clicks()
    private var cleanEnd: DispatchWorkItem?
    static let mine: Int64 = 0x5045  // marks keys Perch presses itself

    private var hyper = false
    private var wantsKeys: Bool {
        Prefs.hyper || cleaning != nil || Prefs.holdToQuit || Prefs.showKeys || Prefs.typingSounds
            || (Prefs.expandSnippets && !Hub.shared.snippets.value.isEmpty)
    }

    /// Starts or stops listening to match the settings.
    func update() {
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
            CFMachPortInvalidate(t)
            tap = nil
            source = nil
        }
        hyper = false
        Hyper.update()
        guard Access.accessibility else { return }
        var mask: UInt64 = 0
        if Prefs.replaceHUD || cleaning != nil { mask |= 1 << 14 }  // media keys
        if wantsKeys { mask |= 1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue }
        if Prefs.showCaps || Prefs.knockKey != 0 { mask |= 1 << CGEventType.flagsChanged.rawValue }
        if Prefs.knockKey != 0 { mask |= 1 << CGEventType.keyDown.rawValue }
        guard mask != 0 else { return }
        tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, e, _ in
                MainActor.assumeIsolated { Keys.shared.handle(type, e) } ? nil : Unmanaged.passUnretained(e)
            }, userInfo: nil)
        guard let t = tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    /// True when Perch dealt with the event and nothing else should see it.
    private func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        if e.getIntegerValueField(.eventSourceUserData) == Self.mine { return false }
        if type.rawValue == 14 {
            guard let n = NSEvent(cgEvent: e), n.subtype.rawValue == 8 else { return false }
            if cleaning != nil { return true }
            return media(
                key: Int((n.data1 & 0xFFFF0000) >> 16), down: (n.data1 & 0xFF00) >> 8 == 0xA,
                fine: n.modifierFlags.isSuperset(of: [.shift, .option]))
        }
        if type == .flagsChanged {
            let on = e.flags.contains(.maskAlphaShift)
            if Prefs.knockKey != 0 { Knock.shared.modifier(e) }
            if on != caps {
                caps = on
                if Prefs.showCaps {
                    Islands.shared.show(
                        Toast(symbol: on ? "capslock.fill" : "capslock", title: on ? "Caps Lock is on" : "Caps Lock is off"), for: 1.2)
                }
            }
            return false
        }
        if cleaning != nil { return true }
        if type == .keyDown { Knock.shared.taps.other() }  // a shortcut, not a tap
        let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
        let again = e.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if Prefs.hyper {
            if code == kVK_F18 {
                hyper = type == .keyDown
                return true
            }
            if hyper { e.flags.formUnion([.maskCommand, .maskAlternate, .maskControl, .maskShift]) }
        }
        if Prefs.holdToQuit, code == kVK_ANSI_Q { if let r = quit(type, e, again) { return r } }
        guard type == .keyDown else { return false }
        let secret = IsSecureEventInputEnabled()
        if Prefs.typingSounds, !again, !secret { clicks.play() }
        guard !secret else {
            typed = ""
            return false
        }
        if Prefs.showKeys, let k = Self.name(e, code) { Islands.shared.show(Toast(symbol: "keyboard", title: k), for: 1.2) }
        return expand(e, code)
    }

    // MARK: volume and brightness keys

    private func media(key: Int, down: Bool, fine: Bool) -> Bool {
        let step: Float = fine ? 1 / 64 : 1 / 16
        let s = Hub.shared.sound
        switch key {
        case 0, 1:
            guard s.adjustable else { return false }
            if down {
                s.setVolume(s.volume + (key == 0 ? step : -step))
                s.announce()
            }
        case 7:
            guard s.adjustable else { return false }
            if down {
                s.toggleMute()
                s.announce()
            }
        case 2, 3:
            guard Monitors.nudge(down ? (key == 2 ? step : -step) : 0) != nil else { return false }
        default: return false
        }
        return true
    }

    // MARK: hold ⌘Q

    private func quit(_ t: CGEventType, _ e: CGEvent, _ again: Bool) -> Bool? {
        let only = e.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == .maskCommand
        if t == .keyUp {
            if quitTimer != nil {
                quitTimer?.cancel()
                quitTimer = nil
                Islands.shared.active?.hideToast()
                return true
            }
            return nil
        }
        guard only, let a = NSWorkspace.shared.frontmostApplication else { return nil }
        if quitTimer != nil || again { return true }
        Islands.shared.show(Toast(symbol: "power", title: "Keep holding to quit", detail: a.localizedName, color: Look.accent), for: 1.4)
        let w = DispatchWorkItem {
            MainActor.assumeIsolated {
                a.terminate()
                Keys.shared.quitTimer = nil
            }
        }
        quitTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: w)
        return true
    }

    // MARK: snippets

    private func expand(_ e: CGEvent, _ code: Int) -> Bool {
        guard Prefs.expandSnippets, e.flags.intersection([.maskCommand, .maskControl]).isEmpty else {
            typed = ""
            return false
        }
        if code == kVK_Delete {
            _ = typed.popLast()
            return false
        }
        var n = 0
        var u = [UniChar](repeating: 0, count: 4)
        e.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &n, unicodeString: &u)
        let s = String(utf16CodeUnits: u, count: n)
        guard let c = s.unicodeScalars.first, c.value >= 32, c.value < 0xF700 || c.value > 0xF8FF else {
            typed = ""
            return false
        }
        typed = String((typed + s).suffix(40))
        guard let hit = Self.match(typed, Hub.shared.snippets.value) else { return false }
        typed = ""
        for _ in 0..<(hit.trigger.count - 1) { Self.press(kVK_Delete) }
        Self.paste(hit.text)
        return true
    }
    nonisolated static func match(_ typed: String, _ all: [Snippet]) -> Snippet? {
        all.filter { $0.trigger.count > 1 && typed.hasSuffix($0.trigger) }.max { $0.trigger.count < $1.trigger.count }
    }
    static func press(_ code: Int, _ flags: CGEventFlags = []) {
        let s = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let k = CGEvent(keyboardEventSource: s, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            k.flags = flags
            k.setIntegerValueField(.eventSourceUserData, value: mine)
            k.post(tap: .cghidEventTap)
        }
    }
    /// Pastes into the app in front, then puts back what was on the clipboard.
    static func paste(_ s: String) {
        let b = NSPasteboard.general
        let old = (b.pasteboardItems ?? []).map { i in
            let n = NSPasteboardItem()
            for t in i.types { if let d = i.data(forType: t) { n.setData(d, forType: t) } }
            return n
        }
        b.clearContents()
        let i = NSPasteboardItem()
        i.setString(s, forType: .string)
        i.setString("", forType: .init("org.nspasteboard.TransientType"))
        b.writeObjects([i])
        let count = b.changeCount
        press(kVK_ANSI_V, .maskCommand)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if b.changeCount == count {
                b.clearContents()
                b.writeObjects(old)
            }
        }
    }

    private static func name(_ e: CGEvent, _ code: Int) -> String? {
        let f = e.flags
        let m = [(CGEventFlags.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")].filter { f.contains($0.0) }
            .map(\.1).joined()
        guard f.contains(.maskCommand) || f.contains(.maskControl) || f.contains(.maskAlternate) else { return nil }  // plain typing stays private
        let special = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "esc", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        ]
        return m + (special[code] ?? NSEvent(cgEvent: e)?.charactersIgnoringModifiers?.uppercased() ?? "")
    }

    // MARK: cleaning

    func clean(for seconds: TimeInterval = 30) {
        guard Access.need(accessibilityFor: "Locking the keyboard") else { return }
        cleaning = Date().addingTimeInterval(seconds)
        update()
        Islands.shared.show(
            Toast(
                symbol: "keyboard.badge.ellipsis", title: "Keyboard is locked for cleaning", detail: "Unlocks in \(Int(seconds)) seconds"),
            for: 4)
        let w = DispatchWorkItem { MainActor.assumeIsolated { Keys.shared.stopCleaning() } }
        cleanEnd = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }
    func stopCleaning() {
        guard cleaning != nil else { return }
        cleanEnd?.cancel()
        cleaning = nil
        update()
        Islands.shared.show(Toast(symbol: "keyboard", title: "Keyboard is unlocked"))
    }
}

/// A soft key click, made here rather than sampled from a real keyboard.
@MainActor
final class Clicks {
    private lazy var players: [AVAudioPlayer] = (0..<6).compactMap { i in
        let p = try? AVAudioPlayer(data: Self.wave(pitch: 1 + Double(i) * 0.05))
        p?.volume = 0.35
        p?.prepareToPlay()
        return p
    }
    private var n = 0
    func play() {
        guard !players.isEmpty else { return }
        n = (n + Int.random(in: 1...3)) % players.count
        players[n].currentTime = 0
        players[n].play()
    }
    nonisolated static func wave(pitch: Double) -> Data {
        let rate = 44100.0
        let count = 1800
        var pcm = Data(capacity: count * 2)
        for i in 0..<count {
            let t = Double(i) / rate
            let v = Double.random(in: -1...1) * exp(-t * 700) * 0.6 + sin(2 * .pi * 320 * pitch * t) * exp(-t * 220) * 0.5
            withUnsafeBytes(of: Int16(max(-1, min(1, v)) * 30000).littleEndian) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func u32(_ x: Int) { withUnsafeBytes(of: UInt32(x).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ x: Int) { withUnsafeBytes(of: UInt16(x).littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: "RIFF".utf8)
        u32(36 + pcm.count)
        d.append(contentsOf: "WAVEfmt ".utf8)
        u32(16)
        u16(1)
        u16(1)
        u32(44100)
        u32(88200)
        u16(2)
        u16(16)
        d.append(contentsOf: "data".utf8)
        u32(pcm.count)
        d.append(pcm)
        return d
    }
}
