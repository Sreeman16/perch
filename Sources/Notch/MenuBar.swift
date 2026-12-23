import CoreMediaIO
import SwiftUI

/// Hides menu bar icons left of the arrow by making an invisible item very wide.
@MainActor
final class MenuBar: NSObject {
    static let shared = MenuBar()
    private var arrow: NSStatusItem?, spacer: NSStatusItem?
    private(set) var hidden = false
    func update() {
        guard Prefs.hideIcons else {
            [arrow, spacer].compactMap { $0 }.forEach(NSStatusBar.system.removeStatusItem)
            arrow = nil
            spacer = nil
            hidden = false
            return
        }
        guard arrow == nil else { return }
        // Newer items appear further left, so the spacer lands just left of the arrow.
        let a = NSStatusBar.system.statusItem(withLength: 22)
        a.autosaveName = "PerchArrow"
        let s = NSStatusBar.system.statusItem(withLength: 12)
        s.autosaveName = "PerchSpacer"
        a.button?.target = self
        a.button?.action = #selector(toggle)
        s.button?.title = "|"
        s.button?.toolTip = "Hold ⌘ and drag icons to the left of this line"
        arrow = a
        spacer = s
        set(false)
    }
    @objc private func toggle() { set(!hidden) }
    private func set(_ h: Bool) {
        hidden = h
        spacer?.length = h ? 10_000 : 12
        spacer?.button?.title = h ? "" : "|"
        arrow?.button?.image = NSImage(
            systemSymbolName: h ? "chevron.left" : "chevron.right", accessibilityDescription: h ? "Show hidden icons" : "Hide icons")
    }
}

/// A black strip behind the menu bar, so the notch blends in.
@MainActor
final class NotchHider {
    static let shared = NotchHider()
    private var windows: [NSWindow] = []
    func update() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        guard Prefs.hideNotch else { return }
        for s in NSScreen.screens where s.safeAreaInsets.top > 0 {
            let h = s.safeAreaInsets.top
            let w = IslandPanel(
                contentRect: NSRect(x: s.frame.minX, y: s.frame.maxY - h, width: s.frame.width, height: h),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.backgroundColor = .black
            w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
            w.ignoresMouseEvents = true
            w.hasShadow = false
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            w.hidesOnDeactivate = false
            w.isReleasedWhenClosed = false
            w.orderFrontRegardless()
            windows.append(w)
        }
    }
}
