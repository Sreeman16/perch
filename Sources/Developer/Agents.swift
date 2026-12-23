import SwiftUI

/// Says when Claude Code finishes or is waiting. A hook in Claude Code's settings drops a small file here; Perch reads it and deletes it.
@MainActor
final class Agents {
    static let shared = Agents()
    private var watch: DispatchSourceFileSystemObject?
    static var inbox: URL { Files.dir.appendingPathComponent("agents") }
    static var settings: URL { Usage.home.appendingPathComponent(".claude/settings.json").resolvingSymlinksInPath() }
    nonisolated static let mark = "Application Support/Perch/agents"
    nonisolated static let command =
        "d=\"$HOME/Library/Application Support/Perch/agents\"; [ -d \"$d\" ] && cat > \"$d/$$.tmp\" && mv \"$d/$$.tmp\" \"$d/$$.json\"; exit 0"
    nonisolated static let events = ["Stop", "Notification"]
    nonisolated static let flag = "--claude-permission"

    func start() {
        stop()
        guard Prefs.agentAlerts else { return }
        try? FileManager.default.createDirectory(at: Self.inbox, withIntermediateDirectories: true)
        let fd = open(Self.inbox.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { Agents.shared.collect() } }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        watch = s
    }
    /// Without the folder the hook does nothing, so files can't pile up while Perch is closed.
    func stop() {
        watch?.cancel()
        watch = nil
        try? FileManager.default.removeItem(at: Self.inbox)
    }

    private func collect() {
        for u in (try? FileManager.default.contentsOfDirectory(at: Self.inbox, includingPropertiesForKeys: nil)) ?? []
        where u.pathExtension == "json" {
            let d = try? Data(contentsOf: u)
            try? FileManager.default.removeItem(at: u)
            if let d, let t = Self.toast(d) { Islands.shared.show(t, for: 6) }
        }
    }
    static func toast(_ d: Data) -> Toast? {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let e = j["hook_event_name"] as? String,
            events.contains(e)
        else { return nil }
        let folder = (j["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
        if e == "Stop" { return Toast(symbol: "checkmark", title: "Claude is done", detail: folder, color: .green) }
        return Toast(
            symbol: "hand.raised.fill", title: "Claude is waiting for you",
            detail: (j["message"] as? String).map { String($0.prefix(120)) } ?? folder, color: .orange)
    }

    /// Everything else in the file stays as it was.
    nonisolated static func change(_ j: [String: Any], on: Bool, approve: String? = nil) -> [String: Any] {
        var j = j
        var hooks = j["hooks"] as? [String: Any] ?? [:]
        for e in events {
            var groups = hooks[e] as? [[String: Any]] ?? []
            groups.removeAll { ($0["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains(mark) == true } }
            if on { groups.append(["hooks": [["type": "command", "command": command]]]) }
            hooks[e] = groups.isEmpty ? nil : groups
        }
        var asks = hooks["PermissionRequest"] as? [[String: Any]] ?? []
        asks.removeAll { ($0["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.hasSuffix(flag) == true } }
        if let p = approve { asks.append(["hooks": [["type": "command", "command": Fans.quote(p) + " " + flag, "timeout": 70]]]) }
        hooks["PermissionRequest"] = asks.isEmpty ? nil : asks
        j["hooks"] = hooks.isEmpty ? nil : hooks
        return j
    }
    /// Called only when the person flips the switch. Keeps a copy of the file as it was.
    func install(_ on: Bool, approve: Bool = Prefs.agentApprove) -> Bool {
        defer {
            start()
            Approvals.shared.start()
        }
        let program = approve ? Bundle.main.executablePath : nil
        let u = Self.settings
        let fm = FileManager.default
        var j: [String: Any] = [:]
        if fm.fileExists(atPath: u.path) {
            guard let d = try? Data(contentsOf: u), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                return false
            }  // never replace a file that can't be read
            j = o
            let copy = u.deletingLastPathComponent().appendingPathComponent("settings.before-perch.json")
            if !fm.fileExists(atPath: copy.path) { guard (try? d.write(to: copy)) != nil else { return false } }
        } else if !on, !approve {
            return true
        }
        guard
            let out = try? JSONSerialization.data(
                withJSONObject: Self.change(j, on: on, approve: program), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return false }
        try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? out.write(to: u, options: .atomic)) != nil
    }
}
