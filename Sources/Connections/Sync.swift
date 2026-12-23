import SwiftUI

/// Keeps to-dos, notes, snippets, colours and cities the same on every Mac, through ordinary files in iCloud Drive.
@MainActor
final class Sync: ObservableObject {
    static let shared = Sync()
    static var root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
    static var available: Bool { FileManager.default.fileExists(atPath: root.path) }
    @Published private(set) var last: Date?
    @Published private(set) var note: String?
    private var timer: Timer?, busy = false
    struct Part { let name: String, read: () -> [Any], write: ([Any]) -> Void }

    private func part<T: Codable>(_ n: String, _ s: Saved<[T]>) -> Part {
        Part(
            name: n, read: { (try? JSONEncoder().encode(s.value)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] } ?? [] },
            write: { a in
                if let d = try? JSONSerialization.data(withJSONObject: a), let v = try? JSONDecoder().decode([T].self, from: d) {
                    s.value = v
                }
            })
    }
    nonisolated static let own: Set<String> = Backup.skip.union([
        "receiveNearby", "obsidianNote", "knockRunning", "watermarkImage", "syncItems", "syncSettings", "hiddenDisplays", "topOffset",
        "allDisplays",
    ])
    var parts: [Part] {
        let h = Hub.shared
        var p: [Part] = []
        if Prefs.syncItems {
            p += [
                part("To-Do", h.todos), part("Notes", h.notes), part("Snippets", h.snippets), part("Colors", h.colors),
                part("Cities", Cities.shared.list),
            ]
        }
        if Prefs.syncSettings {
            p.append(
                Part(
                    name: "Settings",
                    read: {
                        Backup.clean(Prefs.d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "perch-tests") ?? [:]).filter {
                            !Self.own.contains($0.key)
                        }.sorted { $0.key < $1.key }.map { ["id": $0.key, "v": $0.value] }
                    },
                    write: { a in
                        a.forEach {
                            if let x = $0 as? [String: Any], let k = x["id"] as? String, let v = x["v"], !Self.own.contains(k),
                                !Backup.clean([k: v]).isEmpty
                            {
                                Prefs.d.set(v, forKey: k)
                            }
                        }
                        Everything.update()
                    }))
        }
        return p
    }
    nonisolated private static func key(_ x: Any) -> String {
        (x as? [String: Any]).flatMap { $0["id"] as? String } ?? (x as? [String: Any]).flatMap { $0["name"] as? String } ?? x as? String
            ?? ""
    }
    nonisolated private static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let x = a as? NSObject, let y = b as? NSObject else { return a == nil && b == nil }
        return x.isEqual(y)
    }
    /// Combines two copies using the one they last agreed on. A change always beats a removal, and the newer of two edits wins.
    nonisolated static func merge(base: [Any], mine: [Any], theirs: [Any]) -> [Any] {
        func map(_ a: [Any]) -> [String: Any] { Dictionary(a.map { (key($0), $0) }, uniquingKeysWith: { x, _ in x }) }
        let b = map(base)
        let m = map(mine)
        let t = map(theirs)
        var seen = Set<String>()
        let order = theirs.map(key).filter { m[$0] == nil } + mine.map(key)
        let r = order.filter { seen.insert($0).inserted }.compactMap { k -> Any? in
            if same(m[k], t[k]) || same(t[k], b[k]) { return m[k] }
            if same(m[k], b[k]) { return t[k] }
            guard let x = m[k], let y = t[k] else { return m[k] ?? t[k] }
            func at(_ v: Any) -> Double { (v as? [String: Any])?["edited"] as? Double ?? 0 }
            return at(y) > at(x) ? y : x
        }
        let full = r.filter { ($0 as? [String: Any])?["edited"] == nil || ($0 as? [String: Any])?["text"] as? String != "" }
        return full.isEmpty ? r : full  // an empty first note from a new Mac isn't worth keeping
    }
    func update() {
        timer?.invalidate()
        timer = nil
        guard Prefs.syncItems || Prefs.syncSettings else { return }
        Task { await run() }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in Task { @MainActor in await Sync.shared.run() } }
        timer?.tolerance = 5
    }
    func run() async {
        guard !busy else { return }
        guard Self.available else {
            note = "iCloud Drive is off on this Mac"
            return
        }
        busy = true
        defer { busy = false }
        let dir = Self.root.appendingPathComponent(appName)
        let old = Files.dir.appendingPathComponent("sync")
        for d in [dir, old] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        var bad: String?
        for p in parts {
            let u = dir.appendingPathComponent(p.name + ".json")
            let bu = old.appendingPathComponent(p.name + ".json")
            let r: (exists: Bool, data: Data?) = await Task.detached {
                var d: Data?
                var e: NSError?
                let there = FileManager.default.fileExists(atPath: u.path)
                if there { NSFileCoordinator().coordinate(readingItemAt: u, error: &e) { d = try? Data(contentsOf: $0) } }
                return (there, d)
            }.value
            func list(_ d: Data?) -> [Any]? { d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] } }
            if r.exists, list(r.data) == nil {
                bad = "“\(p.name).json” in iCloud Drive can’t be read, so it was left alone"
                continue
            }
            let theirs = list(r.data) ?? []
            let mine = p.read()
            let all = Self.merge(base: list(try? Data(contentsOf: bu)) ?? [], mine: mine, theirs: theirs)
            guard let d = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { continue }
            if !Self.same(all as NSArray, theirs as NSArray) || !r.exists {
                let ok = await Task.detached {
                    var e: NSError?
                    var ok = false
                    NSFileCoordinator().coordinate(writingItemAt: u, options: .forReplacing, error: &e) {
                        ok = (try? d.write(to: $0, options: .atomic)) != nil
                    }
                    return ok
                }.value
                guard ok else {
                    bad = "iCloud Drive couldn’t be written to"
                    continue
                }
            }
            // Something may have been typed while the file was being saved.
            if !Self.same(all as NSArray, mine as NSArray) {
                let now = p.read()
                p.write(Self.same(now as NSArray, mine as NSArray) ? all : Self.merge(base: mine, mine: now, theirs: all))
            }
            try? d.write(to: bu, options: .atomic)
            last = Date()
        }
        note = bad
    }
}

/// Puts changed settings into effect everywhere.
@MainActor
enum Everything {
    static func update() {
        let h = Hub.shared
        Islands.shared.rebuild()
        HotKeys.update()
        WindowMover.shared.update()
        Keys.shared.update()
        MenuBar.shared.update()
        NotchHider.shared.update()
        Ripples.shared.update()
        FloatingPlayer.update()
        Alerts.shared.update()
        Pointer.shared.update()
        LockScreen.shared.update()
        Pet.shared.update()
        Meetings.shared.update()
        h.clips.update()
        h.watchers.update()
        h.screenTime.update()
        h.weather.refresh()
        extras()
    }
    /// The parts added in version 4.
    static func extras() {
        Shelf.shared.update()
        Knock.shared.update()
        Edges.shared.update()
        Builds.shared.update()
        VPN.shared.start()
        Follow.shared.update()
        TextActions.shared.update()
        FolderRules.shared.update()
        Monitors.shared.update()
        Listening.shared.update()
        LyricsBar.update()
        Routine.shared.update()
    }
}
