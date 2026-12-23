import SwiftUI

@MainActor
final class Todoist: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id: String, title: String, due: String?, urgent: Int
        /// Minutes after midnight, for tasks with a time.
        var at: Int?
        var repeats = false
    }
    static let shared = Todoist()
    @Published private(set) var items: [Item] = []
    @Published private(set) var on = Vault.has("todoist")
    @Published private(set) var note: String?
    static var root = "https://api.todoist.com/api/v1"  // the tests answer by themselves
    private static var base: String { root + "/tasks" }
    private var head: [String: String] {
        ["Authorization": "Bearer " + (Vault.get("todoist").map { String(decoding: $0, as: UTF8.self) } ?? "")]
    }
    /// Dates first, then the more urgent ones.
    nonisolated static func parse(_ j: Any?) -> [Item]? {
        guard let r = (j as? [String: Any])?["results"] as? [[String: Any]] else { return nil }
        return r.compactMap(one).sorted { ($0.due ?? "9999", -$0.urgent) < ($1.due ?? "9999", -$1.urgent) }
    }
    nonisolated static func one(_ t: [String: Any]) -> Item? {
        guard let id = t["id"] as? String, let s = t["content"] as? String else { return nil }
        let due = t["due"] as? [String: Any]
        let when = (due?["date"] as? String).map(moment)
        return Item(
            id: id, title: s, due: when?.day, urgent: t["priority"] as? Int ?? 1, at: when?.at,
            repeats: due?["is_recurring"] as? Bool ?? false)
    }
    /// “2026-12-22”, “2026-12-22T10:00:00” in local time, or with a Z for a fixed moment.
    nonisolated static func moment(_ s: String) -> (day: String, at: Int?) {
        if s.hasSuffix("Z"),
            let d = ISO8601DateFormatter().date(from: s.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression))
        {
            return (Usage.key(d), Clock.minute(d))
        }
        let t = s.dropFirst(11).split(separator: ":").prefix(2).compactMap { Int($0) }
        return (String(s.prefix(10)), t.count == 2 ? t[0] * 60 + t[1] : nil)
    }
    func connect(_ k: String) {
        guard Vault.set("todoist", Data(k.utf8)) else { return NSSound.beep() }
        on = true
        refresh()
        Routine.shared.update()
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
            if let i = await all() {
                items = i
                Routine.shared.hear(i)
            }
        }
    }
    /// Every open task, a page at a time.
    func all() async -> [Item]? {
        var found: [Item] = []
        var cursor: String?
        for _ in 0..<10 {
            let r = await Web.json(Self.base, [("limit", "200")] + (cursor.map { [("cursor", $0)] } ?? []), headers: head)
            note = Web.problem(r.code, "Todoist")
            guard note == nil, let i = Self.parse(r.json) else { return nil }
            found += i
            cursor = (r.json as? [String: Any])?["next_cursor"] as? String
            if cursor == nil { break }
        }
        return found.sorted { ($0.due ?? "9999", -$0.urgent) < ($1.due ?? "9999", -$1.urgent) }
    }

    // MARK: the daily routine
    nonisolated static func fields(_ s: Step) -> [String: Any] {
        let d = ["every": "every day", "weekdays": "every weekday", "weekends": "every sat, sun"][s.days.rawValue]!
        return ["content": s.text, "due_string": d + String(format: " at %02d:%02d", s.start / 60, s.start % 60), "due_lang": "en"]
    }
    /// The project with this name, made if it isn’t there. Without one, tasks go to the Inbox.
    func project(_ name: String) async -> String? {
        let r = await Web.json(Self.root + "/projects", [("limit", "200")], headers: head)
        let p = ((r.json as? [String: Any])?["results"] as? [[String: Any]])?.first { $0["name"] as? String == name }
        if let id = p?["id"] as? String { return id }
        guard Web.problem(r.code, "Todoist") == nil else { return nil }
        return (await Web.json(Self.root + "/projects", headers: head, body: ["name": name]).json as? [String: Any])?["id"] as? String
    }
    private func send(_ path: String, _ b: [String: Any]) async -> Item? {
        let r = await Web.json(Self.base + path, headers: head, body: b)
        note = Web.problem(r.code, "Todoist")
        return note == nil ? (r.json as? [String: Any]).flatMap(Self.one) : nil
    }
    func create(_ s: Step, _ project: String?) async -> Item? {
        await send("", Self.fields(s).merging(project.map { ["project_id": $0] } ?? [:]) { a, _ in a })
    }
    func change(_ s: Step) async -> Item? { await send("/" + s.todoist!, Self.fields(s)) }
    /// Finishes a repeating task for one day. One that has already moved on is left alone, or it would skip a day.
    func finish(_ id: String, on day: String) async -> Bool {
        let r = await Web.json("\(Self.base)/\(id)", headers: head)
        if r.code == 404 { return true }  // it was deleted there
        guard Web.problem(r.code, "Todoist") == nil, let i = (r.json as? [String: Any]).flatMap(Self.one) else { return false }
        guard let due = i.due, due <= day else { return true }
        return Web.problem(await Web.json("\(Self.base)/\(id)/close", headers: head, body: [:]).code, "Todoist") == nil
    }
    nonisolated static func fields(_ e: Entry) -> [String: Any] {
        var f: [String: Any] = ["content": e.title]
        if e.urgent > 1 { f["priority"] = e.urgent }
        if let d = e.day {
            let at = e.minute.map { String(format: " at %02d:%02d", $0 / 60, $0 % 60) } ?? ""
            f["due_string"] = e.again.map { "\($0.words)\(at) starting \(spoken(d))" } ?? Usage.key(d) + at
            f["due_lang"] = "en"
        }
        return f
    }
    /// “28 Dec 2026”.
    nonisolated private static func spoken(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy"
        return f.string(from: d)
    }
    /// The names behind “#”, read once in a while.
    @Published private(set) var projects: [String: String] = [:]
    private var asked = Date.distantPast
    func learnProjects() async {
        guard on, Date().timeIntervalSince(asked) > 300 else { return }
        let r = await Web.json(Self.root + "/projects", [("limit", "200")], headers: head)
        guard let p = (r.json as? [String: Any])?["results"] as? [[String: Any]] else { return }
        asked = Date()
        projects = Dictionary(
            p.compactMap { x in (x["name"] as? String).flatMap { n in (x["id"] as? String).map { (Routine.plain(n), $0) } } },
            uniquingKeysWith: { a, _ in a })
    }
    /// The new task, or nil and a note saying why not.
    func add(_ e: Entry) async -> Item? {
        if e.list != nil { await learnProjects() }
        var f = Self.fields(e)
        if let l = e.list {
            if let p = projects[Routine.plain(l)] { f["project_id"] = p } else { f["content"] = "\(e.title) #\(l)" }
        }
        let i = await send("", f)
        if i != nil { refresh() }
        return i
    }
    func remove(_ id: String) async -> Bool {
        let r = await Web.json("\(Self.base)/\(id)", headers: head, method: "DELETE")
        refresh()
        return Web.problem(r.code, "Todoist") == nil
    }
    func complete(_ i: Item) {
        items.removeAll { $0 == i }
        Task { @MainActor in
            let r = await Web.json("\(Self.base)/\(i.id)/close", headers: head, body: [:])
            if let p = Web.problem(r.code, "Todoist") {
                note = p
            }
            refresh()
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
                TaskField(place: .todoist)
                if let n = t.note { Text(n).font(.system(size: 12)).foregroundStyle(.orange) }
                if t.items.isEmpty {
                    Empty(symbol: "checkmark.circle", title: "All done")
                } else {
                    Rows { ForEach(t.items) { i in line(i.title, i.due, i.at, i.urgent > 2 ? Look.accent : Look.dim) { t.complete(i) } } }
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
                    Rows { ForEach(o.items) { i in line(i.title, nil, nil, Look.dim) { o.complete(i) } } }
                }
            }.onAppear { o.refresh() }
        }
    }
    private func line(_ s: String, _ due: String?, _ at: Int?, _ c: Color, _ f: @escaping () -> Void) -> some View {
        Row {
            Button(action: f) { Image(systemName: "circle").font(.system(size: 15)).foregroundStyle(c) }.buttonStyle(.plain)
                .accessibilityLabel("Complete \(s)")
            Text(s).lineLimit(1)
            Spacer(minLength: 8)
            if let due { Text(Self.day(due) + (at.map { ", " + Clock.show($0) } ?? "")).font(.system(size: 12)).foregroundStyle(Look.dim) }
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
