import SwiftUI

let appName = "Perch"

@MainActor
func showAlert(_ title: String, _ message: String) {
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = title
    a.informativeText = message
    a.runModal()
}

enum Look {
    static let card = Color(red: 0.11, green: 0.11, blue: 0.118)
    static let raised = Color(red: 0.19, green: 0.19, blue: 0.2)
    static let dim = Color(red: 0.62, green: 0.62, blue: 0.64)
    static let accents: [(name: String, color: Color)] = [
        ("Red", Color(red: 1, green: 0.27, blue: 0.23)), ("Orange", Color(red: 1, green: 0.58, blue: 0.1)),
        ("Green", Color(red: 0.2, green: 0.8, blue: 0.4)), ("Blue", Color(red: 0.2, green: 0.56, blue: 1)),
        ("Purple", Color(red: 0.7, green: 0.42, blue: 1)), ("Pink", Color(red: 1, green: 0.35, blue: 0.62)),
    ]
    static var accent: Color {
        let n = Prefs.d.string(forKey: "accent") ?? ""
        return accents.first { $0.name == n }?.color ?? accents[0].color
    }
    static var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var move: Animation { calm ? .easeOut(duration: 0.15) : .spring(response: Prefs.pace, dampingFraction: 0.82) }
}

func clock(_ s: TimeInterval) -> String {
    let t = max(0, Int(s.rounded(.up)))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}
