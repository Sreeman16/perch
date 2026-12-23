import SwiftUI

/// Backing up settings.
@MainActor
enum Backup {
    /// Things that change other programs or need setting up on each Mac are left out.
    nonisolated static let skip: Set<String> = [
        "faceUnlock", "faceRenewed", "agentAlerts", "agentApprove", "welcomed", "knockRunning", "listening",
    ]
    nonisolated static func clean(_ d: [String: Any]) -> [String: Any] {
        d.filter { k, v in !skip.contains(k) && !k.hasPrefix("NS") && !k.hasPrefix("Apple") && (v is NSNumber || v is String) }
    }
    static func save() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(appName) Settings.plist"
        guard p.runModal() == .OK, let u = p.url else { return }
        let d = clean(UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:])
        do { try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: u) } catch {
            showAlert("The settings couldn’t be saved", error.localizedDescription)
        }
    }
    static func restore() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.propertyList]
        guard p.runModal() == .OK, let u = p.url else { return }
        guard let d = try? Data(contentsOf: u), let j = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any]
        else { return showAlert("That isn’t a settings file", "Nothing was changed.") }
        clean(j).forEach { UserDefaults.standard.set($1, forKey: $0) }
        showAlert("Settings restored", "Quit and reopen \(appName) to use all of them.")
    }
}
