import SwiftUI

/// Staying out of the way in chosen apps.
@MainActor
final class Away: ObservableObject {
    static let shared = Away()
    let apps = Saved("away", [String]())
    private var token: NSObjectProtocol?
    func start() {
        if token == nil {
            token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { Away.shared.apply() } }
        }
        apply()
    }
    func apply(_ front: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
        let hide = front.map(apps.value.contains) ?? false
        for i in Islands.shared.all where i.panel.ignoresMouseEvents != hide && !i.lifted {
            i.panel.ignoresMouseEvents = hide
            i.panel.alphaValue = hide ? 0 : 1
        }
    }
    func add() {
        for b in Blocker.pick() where !apps.value.contains(b) { apps.value.append(b) }
        objectWillChange.send()
        apply()
    }
}
