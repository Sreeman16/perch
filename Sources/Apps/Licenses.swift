import SwiftUI

/// License keys, kept in the keychain.
struct LicenseKey: Codable, Identifiable, Equatable {
    var id = UUID()
    var app: String, email: String, key: String
}

@MainActor
final class Licenses: ObservableObject {
    static let shared = Licenses()
    @Published private(set) var items: [LicenseKey] = []
    private var loaded = false
    func load() {
        guard !loaded else { return }
        loaded = true
        items = Vault.get("licenses").flatMap { try? JSONDecoder().decode([LicenseKey].self, from: $0) } ?? []
    }
    func change(_ f: (inout [LicenseKey]) -> Void) {
        load()
        var n = items
        f(&n)
        guard let d = try? JSONEncoder().encode(n), Vault.set("licenses", d) else {
            return showAlert("The keychain didn’t accept it", "Nothing was changed.")
        }
        items = n
    }
    nonisolated static func masked(_ k: String) -> String { k.count <= 6 ? "••••••" : "••••••" + k.suffix(4) }
    /// Marked so clipboard histories, Perch's included, leave it out.
    static func copy(_ s: String) {
        let b = NSPasteboard.general
        let i = NSPasteboardItem()
        i.setString(s, forType: .string)
        i.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        b.clearContents()
        b.writeObjects([i])
        Islands.shared.active?.flash("Copied")
    }
}

struct LicensesTab: View {
    @ObservedObject private var all = Licenses.shared
    @State private var app = ""
    @State private var email = ""
    @State private var key = ""
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Field(prompt: "App", text: $app).frame(width: 130)
                Field(prompt: "Email", text: $email).frame(width: 170)
                Field(prompt: "License key", text: $key, submit: add)
                Pill("Add", action: add)
            }
            if all.items.isEmpty {
                Empty(symbol: "key.fill", title: "Your license keys in one place", detail: "They’re stored in this Mac’s keychain.")
            } else {
                Rows {
                    ForEach(all.items) { i in
                        Row(height: 48) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.app).fontWeight(.semibold)
                                Text(i.email.isEmpty ? "No email" : i.email).font(.system(size: 12)).foregroundStyle(Look.dim)
                            }.lineLimit(1)
                            Spacer()
                            Text(Licenses.masked(i.key)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Look.dim)
                            Pill("Copy") { Licenses.copy(i.key) }
                            Round("xmark", "Remove \(i.app)", side: 24) {
                                let q = NSAlert()
                                q.messageText = "Remove the key for \(i.app)?"
                                q.informativeText = "This can’t be undone."
                                q.addButton(withTitle: "Remove")
                                q.addButton(withTitle: "Cancel")
                                NSApp.activate(ignoringOtherApps: true)
                                if q.runModal() == .alertFirstButtonReturn { all.change { $0.removeAll { $0.id == i.id } } }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { all.load() }
    }
    private func add() {
        guard !app.isEmpty, !key.isEmpty else { return }
        all.change { $0.insert(.init(app: app, email: email, key: key), at: 0) }
        app = ""
        key = ""
    }
}
