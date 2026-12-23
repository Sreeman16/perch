import SwiftUI
import UniformTypeIdentifiers

struct LauncherTab: View {
    let act: (IslandController.Act) -> Void
    @ObservedObject private var apps = Hub.shared.launcher
    @State private var link: String?
    /// "example.com" is enough; only web pages are accepted.
    static func web(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let u = URL(string: t.contains("://") ? t : "https://" + t), ["https", "http"].contains(u.scheme), let h = u.host,
            h.contains(".") || h == "localhost"
        else { return nil }
        return u
    }
    static func fromDock() -> [String] {
        (CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] ?? []).compactMap {
            (($0["tile-data"] as? [String: Any])?["file-data"] as? [String: Any])?["_CFURLString"] as? String
        }
        .compactMap { $0.hasPrefix("file:") ? URL(string: $0)?.path : $0 }.filter { FileManager.default.fileExists(atPath: $0) }
    }
    var body: some View {
        VStack(spacing: 8) {
            if link != nil {
                HStack(spacing: 8) {
                    Field(prompt: "Web address", text: Binding(get: { link ?? "" }, set: { link = $0 }), submit: addLink)
                    Pill("Add", action: addLink)
                    Pill("Cancel") { link = nil }
                }
            }
            grid
        }
    }
    private func addLink() {
        guard let u = Self.web(link ?? "") else { return NSSound.beep() }
        if !apps.value.contains(u.absoluteString) { apps.value.append(u.absoluteString) }
        link = nil
    }
    private var grid: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                ForEach(apps.value, id: \.self) { p in
                    if p.hasPrefix("http"), let u = URL(string: p) {
                        Button {
                            act(.close)
                            NSWorkspace.shared.open(u)
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: "link").font(.system(size: 18, weight: .medium)).frame(width: 40, height: 40).background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Look.raised)
                                ).frame(height: 46)
                                Text((u.host ?? p).replacingOccurrences(of: "www.", with: "")).font(.system(size: 11)).lineLimit(1)
                            }.frame(maxWidth: .infinity).frame(height: 78).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(p).contextMenu { Button("Remove") { apps.value.removeAll { $0 == p } } }
                    } else {
                        Button {
                            act(.close)
                            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: .init())
                        } label: {
                            VStack(spacing: 4) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 46, height: 46)
                                Text(((p as NSString).lastPathComponent as NSString).deletingPathExtension).font(.system(size: 11))
                                    .lineLimit(1)
                            }.frame(maxWidth: .infinity).frame(height: 78).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).contextMenu { Button("Remove") { apps.value.removeAll { $0 == p } } }
                    }
                }
                Tile(symbol: "plus", label: "Add App", height: 78) { add() }
                Tile(symbol: "link", label: "Add Link", height: 78) { link = "" }
            }
        }
        .onAppear { if apps.value.isEmpty { apps.value = Self.fromDock() } }
    }
    private func add() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK { for u in p.urls where !apps.value.contains(u.path) { apps.value.append(u.path) } }
    }
}
