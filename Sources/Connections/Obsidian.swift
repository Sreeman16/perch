import SwiftUI

/// Works on one Markdown note. Only the line that is ticked or added ever changes.
@MainActor
final class Obsidian: ObservableObject {
    struct Item: Identifiable, Equatable {
        let line: Int, raw: String, title: String
        var id: Int { line }
    }
    static let shared = Obsidian()
    @Published private(set) var items: [Item] = []
    @Published private(set) var note: String?
    @Published private(set) var file: URL? = Prefs.d.string(forKey: "obsidianNote").map { URL(fileURLWithPath: $0) }

    nonisolated static func open(in s: String) -> [Item] {
        var code = false
        return s.components(separatedBy: "\n").enumerated().compactMap { i, l in
            let t = l.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\r")))
            if t.hasPrefix("```") || t.hasPrefix("~~~") { code.toggle() }
            guard !code, let r = t.range(of: "^([-*+]|[0-9]+[.)]) \\[ \\] ", options: .regularExpression) else { return nil }
            let title = String(t[r.upperBound...])
            return title.isEmpty ? nil : Item(line: i, raw: l, title: title)
        }
    }
    /// Nil when the line is no longer there, so nothing else can be changed by mistake.
    nonisolated static func ticking(_ i: Item, in s: String) -> String? {
        var l = s.components(separatedBy: "\n")
        guard let n = l.indices.contains(i.line) && l[i.line] == i.raw ? i.line : l.firstIndex(of: i.raw), let r = l[n].range(of: "[ ]")
        else { return nil }
        l[n].replaceSubrange(r, with: "[x]")
        return l.joined(separator: "\n")
    }
    nonisolated static func adding(_ t: String, to s: String) -> String {
        var l = s.components(separatedBy: "\n")
        let cr = l.count > 1 && l[0].hasSuffix("\r") ? "\r" : ""
        if let last = open(in: s).last {
            let pad = last.raw.prefix { $0 == " " || $0 == "\t" }
            l.insert("\(pad)- [ ] \(t)\(cr)", at: last.line + 1)
            return l.joined(separator: "\n")
        }
        return s + (s.isEmpty || s.hasSuffix("\n") ? "" : "\n") + "- [ ] \(t)\(cr)\n"
    }
    func choose() {
        let p = NSOpenPanel()
        p.message = "Choose the note with your checklist"
        p.allowedContentTypes = [.init(filenameExtension: "md")!]
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url else { return }
        use(u)
    }
    func use(_ u: URL?) {
        file = u
        Prefs.d.set(u?.path, forKey: "obsidianNote")
        items = []
        refresh()
    }
    func refresh() {
        guard let f = file else { return }
        if let s = try? String(contentsOf: f, encoding: .utf8) {
            items = Self.open(in: s)
            note = nil
        } else {
            note = "“\(f.lastPathComponent)” can’t be read"
        }
    }
    private func change(_ f: (String) -> String?) {
        guard let u = file, let s = try? String(contentsOf: u, encoding: .utf8) else { return refresh() }
        if let n = f(s) { do { try n.write(to: u, atomically: true, encoding: .utf8) } catch { NSSound.beep() } }
        refresh()
    }
    func complete(_ i: Item) { change { Self.ticking(i, in: $0) } }
    func add(_ t: String) { change { Self.adding(t, to: $0) } }
}
