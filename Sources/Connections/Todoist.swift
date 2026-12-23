import SwiftUI

@MainActor
final class Todoist: ObservableObject {
    struct Item: Identifiable, Equatable { let id: String, title: String, due: String?, urgent: Int }
    static let shared = Todoist()
    @Published private(set) var items: [Item] = []
    @Published private(set) var on = Vault.has("todoist")
    @Published private(set) var note: String?
    private static let base = "https://api.todoist.com/api/v1/tasks"
    private var head: [String: String] {
        ["Authorization": "Bearer " + (Vault.get("todoist").map { String(decoding: $0, as: UTF8.self) } ?? "")]
    }
    /// Dates first, then the more urgent ones.
    nonisolated static func parse(_ j: Any?) -> [Item]? {
        guard let r = (j as? [String: Any])?["results"] as? [[String: Any]] else { return nil }
        return r.compactMap { t in
            guard let id = t["id"] as? String, let s = t["content"] as? String else { return nil }
            return Item(
                id: id, title: s, due: ((t["due"] as? [String: Any])?["date"] as? String).map { String($0.prefix(10)) },
                urgent: t["priority"] as? Int ?? 1)
        }
        .sorted { ($0.due ?? "9999", -$0.urgent) < ($1.due ?? "9999", -$1.urgent) }
    }
    func connect(_ k: String) {
        guard Vault.set("todoist", Data(k.utf8)) else { return NSSound.beep() }
        on = true
        refresh()
    }
    func forget() {
        Vault.remove("todoist")
        on = false
        items = []
        note = nil
    }
    func refresh() {
        guard on else { return }
        Task { @MainActor in
            let r = await Web.json(Self.base, [("limit", "200")], headers: head)
            note = Web.problem(r.code, "Todoist")
            if let i = Self.parse(r.json), note == nil { items = i }
        }
    }
    func add(_ s: String) {
        Task { @MainActor in
            let r = await Web.json(Self.base, headers: head, body: ["content": s])
            note = Web.problem(r.code, "Todoist")
            refresh()
        }
    }
    func complete(_ i: Item) {
        items.removeAll { $0 == i }
        Task { @MainActor in
            let r = await Web.json("\(Self.base)/\(i.id)/close", headers: head, body: [:])
            if let p = Web.problem(r.code, "Todoist") {
                note = p
                refresh()
            }
        }
    }
}

/// Apple Reminders, Todoist and an Obsidian note, behind one switch.
struct TasksTab: View {
    @AppStorage("taskSource") private var source = "apple"
    @ObservedObject private var t = Todoist.shared
    @ObservedObject private var o = Obsidian.shared
    @State private var new = ""
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach([("apple", "Reminders"), ("todoist", "Todoist"), ("obsidian", "Obsidian")], id: \.0) { k, n in
                    OptionPill(n, on: source == k) { source = k }
                }
                Spacer()
                if source == "todoist", t.on { Pill("Disconnect") { t.forget() } }
                if source == "obsidian", let f = o.file {
                    Pill("Open Note") {
                        if let q = f.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                            let u = URL(string: "obsidian://open?path=" + q)
                        {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    Pill("Change Note") { o.choose() }
                }
            }
            switch source {
            case "todoist": todoist
            case "obsidian": obsidian
            default: RemindersTab()
            }
        }
    }
    @ViewBuilder private var todoist: some View {
        if !t.on {
            VStack(spacing: 10) {
                Empty(
                    symbol: "checkmark.circle", title: "Your Todoist tasks",
                    detail:
                        "Copy your API token from Todoist’s settings, under Integrations. It’s kept in your keychain and sent only to Todoist.",
                    button: "Open Todoist Settings"
                ) { NSWorkspace.shared.open(URL(string: "https://app.todoist.com/app/settings/integrations/developer")!) }
                KeyField(prompt: "Paste the token") { t.connect($0) }
            }
        } else {
            VStack(spacing: 8) {
                Field(prompt: "Add to Todoist", text: $new) {
                    let s = new.trimmingCharacters(in: .whitespaces)
                    if !s.isEmpty {
                        t.add(s)
                        new = ""
                    }
                }
                if let n = t.note { Text(n).font(.system(size: 12)).foregroundStyle(.orange) }
                if t.items.isEmpty {
                    Empty(symbol: "checkmark.circle", title: "All done")
                } else {
                    Rows { ForEach(t.items) { i in line(i.title, i.due, i.urgent > 2 ? Look.accent : Look.dim) { t.complete(i) } } }
                }
            }.onAppear { t.refresh() }
        }
    }
    @ViewBuilder private var obsidian: some View {
        if o.file == nil {
            Empty(
                symbol: "doc.text", title: "A checklist from Obsidian",
                detail: "Choose a note. Its open checkboxes appear here, ready to tick.", button: "Choose Note"
            ) { o.choose() }
        } else {
            VStack(spacing: 8) {
                Field(prompt: "Add to \(o.file!.deletingPathExtension().lastPathComponent)", text: $new) {
                    let s = new.trimmingCharacters(in: .whitespaces)
                    if !s.isEmpty {
                        o.add(s)
                        new = ""
                    }
                }
                if let n = o.note { Text(n).font(.system(size: 12)).foregroundStyle(.orange) }
                if o.items.isEmpty {
                    Empty(symbol: "checkmark.circle", title: "All done")
                } else {
                    Rows { ForEach(o.items) { i in line(i.title, nil, Look.dim) { o.complete(i) } } }
                }
            }.onAppear { o.refresh() }
        }
    }
    private func line(_ s: String, _ due: String?, _ c: Color, _ f: @escaping () -> Void) -> some View {
        Row {
            Button(action: f) { Image(systemName: "circle").font(.system(size: 15)).foregroundStyle(c) }.buttonStyle(.plain)
                .accessibilityLabel("Complete \(s)")
            Text(s).lineLimit(1)
            Spacer(minLength: 8)
            if let due { Text(Self.day(due)).font(.system(size: 12)).foregroundStyle(Look.dim) }
        }
    }
    static func day(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s) else { return s }
        return Calendar.current.isDateInToday(d) ? "Today" : d.formatted(.dateTime.day().month())
    }
}
