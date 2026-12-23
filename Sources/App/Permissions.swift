import CoreWLAN
import SwiftUI

@MainActor
enum Access {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screen: Bool { CGPreflightScreenCaptureAccess() }
    /// macOS shows its own question the first time; afterwards this opens the right page in System Settings.
    static func askAccessibility() {
        if !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) { open("Accessibility") }
    }
    static func askScreen() { if !CGRequestScreenCaptureAccess() { open("ScreenCapture") } }
    static func open(_ page: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(page)")!)
    }
    /// True when allowed. Otherwise says what is missing in the notch.
    static func need(accessibilityFor what: String) -> Bool {
        if accessibility { return true }
        Islands.shared.show(
            Toast(
                symbol: "hand.raised.fill", title: "\(what) needs Accessibility", detail: "Allow \(appName) in System Settings",
                color: .orange), for: 5)
        askAccessibility()
        return false
    }
}
