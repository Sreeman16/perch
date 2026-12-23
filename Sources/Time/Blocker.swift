import SwiftUI

/// Hiding distracting apps during focus.
@MainActor
final class Blocker: ObservableObject {
    static let shared = Blocker()
    let apps = Saved("blocked", [String]())
    private var token: NSObjectProtocol?
    func start() {
        guard token == nil else { return }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { n in
            let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let a, let b = a.bundleIdentifier, Blocker.shared.apps.value.contains(b), Hub.shared.pomodoro.phase == .focus,
                    Hub.shared.timer.running
                else { return }
                a.hide()
                Islands.shared.show(
                    Toast(
                        symbol: "moon.fill", title: "\(a.localizedName ?? "That app") can wait", detail: "Back after this focus session",
                        color: Look.accent), for: 2.5)
            }
        }
    }
    func add() {
        for b in Self.pick() where !apps.value.contains(b) { apps.value.append(b) }
        objectWillChange.send()
    }
    static func pick() -> [String] {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        return p.runModal() == .OK ? p.urls.compactMap { Bundle(url: $0)?.bundleIdentifier } : []
    }
    static func name(_ b: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: b).map { $0.deletingPathExtension().lastPathComponent } ?? b
    }
}
