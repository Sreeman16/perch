import Carbon.HIToolbox
import CoreWLAN
import SwiftUI

/// Shortcuts that work in every app. Values are Carbon key codes and modifiers.
@MainActor
enum HotKeys {
    struct Key { let code: Int, mods: Int }
    private static var refs: [EventHotKeyRef] = []
    private static var actions: [UInt32: () -> Void] = [:]
    private static var installed = false

    private static var escapes: [EventHotKeyRef] = []

    private static func install() {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, e, _ in
                    var id = EventHotKeyID()
                    GetEventParameter(
                        e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &id)
                    let n = id.id
                    DispatchQueue.main.async { MainActor.assumeIsolated { if n >= 900 { Escape.press() } else { HotKeys.actions[n]?() } } }
                    return noErr
                }, 1, &spec, nil, nil)
        }
    }
    /// Takes the Esc key with these modifiers, or gives it back.
    static func escape(_ mods: [Int]) {
        install()
        escapes.forEach { UnregisterEventHotKey($0) }
        escapes = []
        for (i, m) in mods.enumerated() {
            var r: EventHotKeyRef?
            if RegisterEventHotKey(
                UInt32(kVK_Escape), UInt32(m), EventHotKeyID(signature: 0x50455243, id: UInt32(900 + i)), GetApplicationEventTarget(), 0, &r
            ) == noErr, let r {
                escapes.append(r)
            }
        }
    }

    static func set(_ keys: [(Key, () -> Void)]) {
        install()
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        actions = [:]
        for (i, k) in keys.enumerated() {
            var r: EventHotKeyRef?
            if RegisterEventHotKey(
                UInt32(k.0.code), UInt32(k.0.mods), EventHotKeyID(signature: 0x50455243, id: UInt32(i + 1)), GetApplicationEventTarget(), 0,
                &r) == noErr, let r
            {
                refs.append(r)
                actions[UInt32(i + 1)] = k.1
            }
        }
    }
}

extension HotKeys {
    /// Registers the shortcuts that are turned on.
    static func update() {
        var k: [(Key, () -> Void)] = [(.init(code: kVK_Space, mods: controlKey | optionKey), { Palette.shared.toggle() })]
        if Prefs.quickAdd { k.append((.init(code: kVK_ANSI_N, mods: controlKey | optionKey), { QuickAdd.shared.toggle() })) }
        if Prefs.switcher { k.append((.init(code: kVK_Tab, mods: optionKey), { Switcher.shared.advance() })) }
        if Prefs.dictation { k.append((.init(code: kVK_ANSI_D, mods: controlKey | optionKey), { Voice.shared.dictate() })) }
        if Prefs.spotlight {
            k.append((.init(code: kVK_ANSI_P, mods: controlKey | optionKey), { Spotlight.shared.toggle() }))
        } else if Spotlight.shared.on {
            Spotlight.shared.toggle()
        }
        if Prefs.plainPaste {
            k.append(
                (
                    .init(code: kVK_ANSI_V, mods: controlKey | optionKey),
                    { if let s = NSPasteboard.general.string(forType: .string), Access.need(accessibilityFor: "Pasting") { Keys.paste(s) } }
                ))
        }
        if Prefs.lens { k.append((.init(code: kVK_ANSI_M, mods: controlKey | optionKey), { Magnifier.shared.toggle() })) }
        if Prefs.textActions { k.append((.init(code: kVK_ANSI_R, mods: controlKey | optionKey), { TextActions.shared.open() })) }
        if Prefs.wheel { k.append((.init(code: kVK_ANSI_A, mods: controlKey | optionKey), { Wheel.shared.toggle() })) }
        if Prefs.snapKeys {
            for (c, z) in [(kVK_LeftArrow, Snap.left), (kVK_RightArrow, .right), (kVK_UpArrow, .full), (kVK_DownArrow, .center)] {
                k.append((.init(code: c, mods: controlKey | optionKey), { WindowMover.shared.snap(z) }))
            }
        }
        set(k)
    }
}
