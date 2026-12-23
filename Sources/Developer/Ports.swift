import SwiftUI

struct Port: Identifiable, Equatable {
    var id: String { "\(pid)-\(port)" }
    let pid: Int32, name: String, port: Int, open: Bool
}

enum Ports {
    static func parse(_ s: String) -> [Port] {
        var pid: Int32 = 0
        var name = ""
        var out: [Port] = []
        for l in s.split(separator: "\n") {
            let v = String(l.dropFirst())
            switch l.first {
            case "p": pid = Int32(v) ?? 0
            case "c": name = v.replacingOccurrences(of: "\\x20", with: " ")
            case "n":
                if let c = v.lastIndex(of: ":"), let n = Int(v[v.index(after: c)...]) {
                    let p = Port(pid: pid, name: name, port: n, open: !["127.0.0.1", "[::1]", "localhost"].contains(String(v[..<c])))
                    if let i = out.firstIndex(where: { $0.id == p.id }) { if p.open { out[i] = p } } else { out.append(p) }
                }
            default: break
            }
        }
        return out.sorted { $0.port < $1.port }
    }
    /// Parts of macOS restart by themselves, so stopping them does nothing good.
    static func system(_ p: Int32) -> Bool {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(p, &b, 4096) > 0 && ["/System/", "/usr/libexec/", "/usr/sbin/"].contains { String(cString: b).hasPrefix($0) }
    }
    static func list() async -> [Port] {
        parse(await Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-u", NSUserName(), "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]).out)
    }
}

struct PortsTab: View {
    @State private var ports: [Port]?
    var body: some View {
        Group {
            if let p = ports, p.isEmpty {
                Empty(symbol: "network", title: "Nothing is listening")
            } else {
                Rows {
                    ForEach(ports ?? []) { p in
                        Row(height: 42) {
                            Text(String(p.port)).font(.system(size: 14, weight: .semibold)).monospacedDigit().frame(
                                width: 64, alignment: .leading)
                            Text(p.name).lineLimit(1)
                            Spacer()
                            Text(p.open ? "Reachable from the network" : "This Mac only").font(.system(size: 12)).foregroundStyle(Look.dim)
                            Pill("Open") { NSWorkspace.shared.open(URL(string: "http://localhost:\(p.port)")!) }
                            if !Ports.system(p.pid) { Pill("Stop") { stop(p) } }
                        }
                    }
                }
            }
        }
        .task { ports = await Ports.list() }
    }
    private func stop(_ p: Port) {
        let q = NSAlert()
        q.messageText = "Stop \(p.name)?"
        q.informativeText = "It’s using port \(p.port). Anything it hasn’t saved is lost."
        q.addButton(withTitle: "Stop")
        q.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard q.runModal() == .alertFirstButtonReturn else { return }
        Task { @MainActor in
            if await Ports.list().contains(p) { kill(p.pid, SIGTERM) }
            try? await Task.sleep(nanoseconds: 800_000_000)
            ports = await Ports.list()
        }  // checked again: numbers get reused
    }
}
