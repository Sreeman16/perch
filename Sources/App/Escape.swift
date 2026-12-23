import Carbon.HIToolbox
import SwiftUI

/// Esc closes whatever Perch has on screen, whichever app is in front. One press closes one thing, the newest kind first.
/// The key is only taken while something is open. The rest of the time it belongs to the app in front.
@MainActor
enum Escape {
    /// Off in tests, so they never take the real key.
    static var live = false
    private(set) static var armed = false
    private static var waiting = false, menus = 0, watching: [Any] = []

    private static var things: [(open: Bool, close: () -> Void)] {
        [
            (Meetings.shared.covering, { Meetings.shared.uncover() }),
            (LongShot.shared.active, { LongShot.shared.cancel() }),
            (Switcher.shared.visible, { Switcher.shared.cancel() }),
            (Wheel.shared.on, { Wheel.shared.close() }),
            (TextActions.shared.panel?.isVisible == true, { TextActions.shared.close() }),
            (Palette.shared.panel?.isVisible == true, { Palette.shared.hide() }),
            (QuickAdd.shared.panel?.isVisible == true, { QuickAdd.shared.hide() }),
            (Voice.shared.dictating, { Voice.shared.cancel() }),
            (Magnifier.shared.on, { Magnifier.shared.stop() }),
            (Spotlight.shared.on, { Spotlight.shared.toggle() }),
            (!Routine.shared.card.isEmpty && Routine.shared.onScreen, { Routine.shared.putAway() }),
            (Islands.shared.all.contains(where: \.opened), { Islands.shared.all.filter(\.opened).forEach { $0.close(animated: true) } }),
            (Shelf.shared.visible, { Shelf.shared.close() }),
        ]
    }
    /// For the live check, when something doesn’t close.
    static var state: String {
        let modes = Islands.shared.all.map { "\($0.island.mode)" }.joined(separator: " ")
        return "\(things.filter(\.open).count) open, \(menus) menus, notch \(modes)"
    }
    static var needed: Bool { things.contains { $0.open } }

    @discardableResult static func press() -> Bool {
        defer { refresh() }
        guard let t = things.first(where: \.open) else { return false }
        t.close()
        return true
    }
    /// Called whenever something opens or closes. Waits a moment so the change is complete.
    static func refresh() {
        guard !waiting else { return }
        waiting = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                waiting = false
                apply()
            }
        }
    }
    private static func apply() {
        armed = needed && menus == 0
        // ⌥ is held down while switching windows.
        if live { HotKeys.escape(!armed ? [] : Switcher.shared.visible ? [0, optionKey] : [0]) }
    }
    static func start() {
        live = true
        // An open menu closes itself with Esc.
        let c = NotificationCenter.default
        watching = [
            c.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    menus += 1
                    apply()
                }
            },
            c.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    menus = max(0, menus - 1)
                    apply()
                }
            },
        ]
        if let m = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: { e in
                let code = e.keyCode
                let w = e.window
                return MainActor.assumeIsolated { () -> Bool in
                    guard code == 53, let w, w === SettingsWindow.current, w.attachedSheet == nil else { return false }
                    w.close()
                    return true
                } ? nil : e
            })
        {
            watching.append(m)
        }
        refresh()
    }
}
