import SwiftUI

/// Groups of files to come back to: the last ten that were cleared, and any that are kept.
@MainActor
final class Shelves: ObservableObject {
    static let shared = Shelves()
    struct Kept: Codable, Identifiable, Equatable {
        var id = UUID()
        var items: [Item]
        var at = Date()
        var stays = false
        init(items: [Item], stays: Bool) {
            self.items = items
            self.stays = stays
        }
        struct Item: Codable, Equatable { let path: String, mark: Data? }
        @MainActor var found: [URL] {
            items.compactMap { Tray.find(.init(path: $0.path, mark: $0.mark)) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        var label: String {
            let n = ((items.first?.path ?? "") as NSString).lastPathComponent
            return items.count > 1 ? "\(n) and \(items.count - 1) more" : n
        }
    }
    @Published private(set) var list: [Kept]
    private let saved: Saved<[Kept]>
    init() {
        let s = Saved("shelves", [Kept]())
        saved = s
        list = s.value
    }
    private func set(_ l: [Kept]) {
        let stays = l.filter(\.stays)
        let rest = l.filter { !$0.stays }.prefix(10)
        list = stays + rest
        saved.value = list
    }
    func remember(_ f: [URL], stays: Bool = false) {
        guard !f.isEmpty, stays || Prefs.keepFiles else { return }
        let p = f.map(\.path)
        let old = list.first { $0.items.map(\.path) == p }
        set(
            [Kept(items: f.map { .init(path: $0.path, mark: try? $0.bookmarkData()) }, stays: stays || old?.stays == true)]
                + list.filter { $0.id != old?.id })
    }
    func remove(_ k: Kept) { set(list.filter { $0.id != k.id }) }
    func forgetRecent() { set(list.filter(\.stays)) }
    func flush() { saved.flush() }
}

struct ShelvesMenu: View {
    @ObservedObject private var s = Shelves.shared
    @ObservedObject private var tray = Hub.shared.tray
    var body: some View {
        if !s.list.isEmpty || !tray.files.isEmpty {
            Menu {
                if !tray.files.isEmpty { Button("Keep This Shelf") { s.remember(tray.files, stays: true) } }
                let k = s.list.filter(\.stays)
                let r = s.list.filter { !$0.stays }
                if !k.isEmpty { Section("Kept") { ForEach(k) { x in Button(x.label) { tray.open(x) } } } }
                if !r.isEmpty { Section("Recent") { ForEach(r) { x in Button(x.label) { tray.open(x) } } } }
                if !s.list.isEmpty {
                    Divider()
                    if !k.isEmpty { Menu("Remove") { ForEach(k) { x in Button(x.label) { s.remove(x) } } } }
                    if !r.isEmpty { Button("Clear Recent") { s.forgetRecent() } }
                }
            } label: {
                Text("Shelves").font(.system(size: 12, weight: .semibold)).fixedSize()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(Look.raised))
        }
    }
}
