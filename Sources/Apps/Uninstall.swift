import SwiftUI

/// Removing apps with the files they leave behind.
struct Leftover: Identifiable, Equatable {
    let url: URL, size: Int64
    var id: URL { url }
}

enum Uninstall {
    struct App: Identifiable, Equatable {
        let url: URL, name: String, bundle: String
        var id: URL { url }
    }
    static func installed(_ dir: URL = URL(fileURLWithPath: "/Applications")) -> [App] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter {
            $0.pathExtension == "app"
        }.compactMap { u in
            guard let b = Bundle(url: u)?.bundleIdentifier, !b.hasPrefix("com.apple."), b != Bundle.main.bundleIdentifier else {
                return nil
            }
            return App(url: u, name: u.deletingPathExtension().lastPathComponent, bundle: b)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static func size(_ u: URL) -> Int64 {
        let k: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        func one(_ f: URL) -> Int64 {
            let v = try? f.resourceValues(forKeys: k)
            return v?.isRegularFile == true ? Int64(v?.totalFileAllocatedSize ?? 0) : 0
        }
        guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: Array(k)) else { return one(u) }
        return e.reduce(one(u)) { $0 + (($1 as? URL).map(one) ?? 0) }
    }
    /// Only files named after the app's own identifier, never ones that belong to another installed app with a longer one.
    static func belongs(_ file: String, to bundle: String, others: [String]) -> Bool {
        let f = file.lowercased()
        let b = bundle.lowercased()
        func fits(_ x: String) -> Bool { f == x || f.hasPrefix(x + ".") }
        return fits(b)
            && !others.contains {
                let o = $0.lowercased()
                return o != b && o.hasPrefix(b + ".") && fits(o)
            }
    }
    static func files(
        of a: App, all: [App], library: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    ) -> [Leftover] {
        [
            "Application Support", "Caches", "Preferences", "Logs", "Containers", "HTTPStorages", "WebKit", "Saved Application State",
            "LaunchAgents",
        ].flatMap { d in
            ((try? FileManager.default.contentsOfDirectory(at: library.appendingPathComponent(d), includingPropertiesForKeys: nil)) ?? [])
                .filter { belongs($0.lastPathComponent, to: a.bundle, others: all.map(\.bundle)) }
        }.map { Leftover(url: $0, size: size($0)) }
    }
}

struct UninstallTab: View {
    @State private var apps: [Uninstall.App] = []
    @State private var chosen: Uninstall.App?
    @State private var found: [Leftover]?
    @State private var query = ""
    @State private var result: String?
    private func text(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    var body: some View {
        VStack(spacing: 8) {
            if let a = chosen {
                HStack(spacing: 10) {
                    Round("chevron.left", "Back") {
                        chosen = nil
                        found = nil
                    }
                    Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 28, height: 28)
                    Text(a.name).font(.system(size: 15, weight: .semibold))
                    Spacer()
                    if let f = found { Pill("Move to Trash, \(text(f.reduce(0) { $0 + $1.size }))") { remove(a, f) } }
                }
                if let f = found {
                    Rows {
                        ForEach(f) { x in
                            Row(action: { NSWorkspace.shared.activateFileViewerSelecting([x.url]) }) {
                                Text(x.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(text(x.size)).foregroundStyle(Look.dim).monospacedDigit().fixedSize()
                            }
                        }
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Field(prompt: "Search \(apps.count) apps", text: $query)
                if let r = result {
                    Text(r).font(.system(size: 12)).foregroundStyle(Look.dim).frame(maxWidth: .infinity, alignment: .leading)
                }
                Rows {
                    ForEach(apps.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { a in
                        Row(action: { pick(a) }) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 22, height: 22)
                            Text(a.name)
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Look.dim)
                        }
                    }
                }
            }
        }
        .task { apps = await Task.detached { Uninstall.installed() }.value }
    }
    private func pick(_ a: Uninstall.App) {
        chosen = a
        result = nil
        let all = apps
        Task {
            let f = await Task.detached { [Leftover(url: a.url, size: Uninstall.size(a.url))] + Uninstall.files(of: a, all: all) }.value
            if chosen == a { found = f }
        }
    }
    private func remove(_ a: Uninstall.App, _ f: [Leftover]) {
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == a.bundle }) {
            return showAlert("\(a.name) is open", "Quit it first, then try again.")
        }
        let q = NSAlert()
        q.messageText = "Move \(a.name) to the Trash?"
        q.informativeText =
            "\(f.count) items, \(text(f.reduce(0) { $0 + $1.size })), including its settings and data. You can put them back until you empty the Trash."
        q.addButton(withTitle: "Move to Trash")
        q.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard q.runModal() == .alertFirstButtonReturn else { return }
        // The app first: if macOS refuses that, its data stays where it is.
        do { try FileManager.default.trashItem(at: a.url, resultingItemURL: nil) } catch {
            return showAlert("\(a.name) couldn’t be removed", error.localizedDescription)
        }
        let kept = f.dropFirst().filter { (try? FileManager.default.trashItem(at: $0.url, resultingItemURL: nil)) == nil }.count
        result = kept == 0 ? "\(a.name) is in the Trash" : "\(a.name) is in the Trash. macOS kept \(kept) of its files."
        apps.removeAll { $0 == a }
        chosen = nil
        found = nil
    }
}
