import Security
import SwiftUI

/// Answers Claude Code's permission prompts from the notch.
///
/// Claude Code runs `Perch --claude-permission` as a hook. That short-lived copy sends the request to the Perch that is running
/// and prints the answer. It checks the code signature of whoever answers, so another program can't pretend to be Perch.
/// No answer means Claude Code asks in its own way, and there is no "always allow" here.
struct PermissionAsk: Equatable {
    var tool: String, detail: String, folder: String?
    /// Questions and plans need more than a yes, so they stay in Claude Code.
    static let skipped: Set<String> = ["AskUserQuestion", "ExitPlanMode", "EnterPlanMode"]

    init?(_ d: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], j["hook_event_name"] as? String == "PermissionRequest",
            let t = j["tool_name"] as? String, !Self.skipped.contains(t), let input = j["tool_input"] as? [String: Any]
        else { return nil }
        tool = Self.visible(t)
        folder = (j["cwd"] as? String).map { Self.visible(URL(fileURLWithPath: $0).lastPathComponent) }
        if t == "Bash", let c = input["command"] as? String {
            // Anything besides the command and its description changes how it runs, so it is shown too.
            let rest = input.filter { !["command", "description"].contains($0.key) }
            detail = c + (rest.isEmpty ? "" : "\n\n" + Self.json(rest))
        } else {
            detail = Self.json(input)
        }
        detail = Self.visible(detail)
    }
    private static func json(_ o: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return "\(o)"
        }
        return String(decoding: d, as: UTF8.self)
    }
    /// Characters that hide or reorder text are spelled out, so what is shown is what would run.
    static func visible(_ s: String) -> String {
        var o = ""
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control where u != "\n" && u != "\t", .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator:
                o += "⟨U+\(String(u.value, radix: 16, uppercase: true))⟩"
            default: o.unicodeScalars.append(u)
            }
        }
        return o
    }
    static func reply(_ allow: Bool) -> Data {
        let d: [String: Any] = allow ? ["behavior": "allow"] : ["behavior": "deny", "message": "Denied from the notch."]
        return try! JSONSerialization.data(
            withJSONObject: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": d]], options: [.sortedKeys])
    }
}

enum Wire {
    static var path: String { Files.dir.appendingPathComponent("ask.sock").path }
    static func address(_ p: String) -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let b = Array(p.utf8)
        guard b.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: b) }
        return a
    }
    static func with<R>(_ a: sockaddr_un, _ f: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
        var a = a
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
    static func write(_ fd: Int32, _ d: Data) -> Bool {
        var at = 0
        while at < d.count {
            let n = d.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + at, d.count - at) }
            if n <= 0 { return false }
            at += n
        }
        return true
    }
    /// The code requirement this copy of Perch was signed with.
    static func ownRequirement() -> SecRequirement? {
        var me: SecCode?
        var file: SecStaticCode?
        var r: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &file) == errSecSuccess, let file,
            SecCodeCopyDesignatedRequirement(file, [], &r) == errSecSuccess
        else { return nil }
        return r
    }
    static func requirementText() -> String? {
        var s: CFString?
        guard let r = ownRequirement(), SecRequirementCopyString(r, [], &s) == errSecSuccess else { return nil }
        return s as String?
    }
    static func isPerch(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        var n = socklen_t(MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &n) == 0, let r = ownRequirement() else { return false }
        let t = withUnsafeBytes(of: &token) { Data($0) }
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: t] as CFDictionary, [], &code) == errSecSuccess, let code else {
            return false
        }
        return SecCodeCheckValidity(code, [], r) == errSecSuccess
    }
}

/// The hook's side. Any problem ends quietly with no answer.
enum PermissionClient {
    static func run() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        if let out = ask(input, path: Wire.path, seconds: 60) { FileHandle.standardOutput.write(out) }
        exit(0)
    }
    static func ask(_ input: Data, path: String, seconds: Int, trusted: (Int32) -> Bool = Wire.isPerch) -> Data? {
        guard PermissionAsk(input) != nil, let a = Wire.address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        guard Wire.with(a, { connect(fd, $0, $1) }) == 0, trusted(fd) else { return nil }
        // The length goes first, so the connection can stay open: closing it tells Perch the question is gone.
        guard input.count < Approvals.limit, Wire.write(fd, withUnsafeBytes(of: UInt32(input.count).bigEndian) { Data($0) } + input) else {
            return nil
        }
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, Int32(seconds * 1000)) == 1 else { return nil }
        var b = [UInt8](repeating: 0, count: 1)
        guard read(fd, &b, 1) == 1 else { return nil }
        return b[0] == UInt8(ascii: "y") ? PermissionAsk.reply(true) : b[0] == UInt8(ascii: "n") ? PermissionAsk.reply(false) : nil
    }
}

@MainActor
final class Approvals: ObservableObject {
    static let shared = Approvals()
    nonisolated static let limit = 4_000_000
    final class Pending {
        let ask: PermissionAsk, fd: Int32
        var watch: DispatchSourceTimer?, shown: Date?
        let since = Date()
        init(_ a: PermissionAsk, _ f: Int32) {
            ask = a
            fd = f
        }
    }
    private(set) var pending: [Pending] = []
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private var tick: Timer?

    func start() {
        stop()
        guard Prefs.agentApprove, let a = Wire.address(Wire.path) else { return }
        unlink(Wire.path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        guard Wire.with(a, { bind(fd, $0, $1) }) == 0, chmod(Wire.path, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            return
        }
        listener = fd
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { Approvals.shared.accept() } }
        s.resume()
        source = s
    }
    func stop() {
        source?.cancel()
        source = nil
        tick?.invalidate()
        tick = nil
        if listener >= 0 {
            close(listener)
            listener = -1
            unlink(Wire.path)
        }
        pending.forEach { close($0.fd) }
        pending = []
    }
    private func accept() {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        var t = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        DispatchQueue.global(qos: .userInitiated).async {
            var d = Data()
            var b = [UInt8](repeating: 0, count: 65536)
            var n = 0
            var want: Int { d.count < 4 ? .max : 4 + d.prefix(4).reduce(0) { $0 << 8 | Int($1) } }
            repeat {
                n = read(fd, &b, b.count)
                if n > 0 { d.append(contentsOf: b[0..<n]) }
            } while n > 0 && d.count < want && d.count < Approvals.limit + 4
            let ask = d.count == want ? PermissionAsk(d.dropFirst(4)) : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { if let ask { Approvals.shared.add(ask, fd) } else { close(fd) } } }
        }
    }
    private func add(_ a: PermissionAsk, _ fd: Int32) {
        pending.append(Pending(a, fd))
        present()
        if tick == nil {
            tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { Approvals.shared.check() } }
        }
    }
    /// Drops requests that were answered in Claude Code, and brings the oldest one back if another message covered it.
    private func check() {
        for p in pending {
            var b: UInt8 = 0
            let n = recv(p.fd, &b, 1, MSG_PEEK | MSG_DONTWAIT)
            if n == 0 || n < 0 && errno != EAGAIN || Date().timeIntervalSince(p.since) > 60 { finish(p, nil) }
        }
        if pending.isEmpty {
            tick?.invalidate()
            tick = nil
        } else {
            present()
        }
    }
    private func present() {
        guard let p = pending.first, let i = Islands.shared.active, i.island.toast?.owner != ObjectIdentifier(p) || i.island.mode == .closed
        else { return }
        var t = Toast(
            symbol: "hand.raised.fill", title: "Claude wants to use \(p.ask.tool)",
            detail: [p.ask.folder, pending.count > 1 ? "\(pending.count - 1) more waiting" : nil].compactMap { $0 }.joined(separator: ", "),
            color: .orange)
        t.long = p.ask.detail
        t.owner = ObjectIdentifier(p)
        t.choices = [
            Choice(title: "Deny") { [weak self] in self?.answer(p, false) },
            Choice(title: "Allow Once") { [weak self] in self?.answer(p, true) },
        ]
        i.show(t, for: 61)
        if i.island.toast == t { p.shown = Date() }
    }
    private func answer(_ p: Pending, _ yes: Bool) {
        // A click meant for something else can land here just as this appears.
        guard let s = p.shown, Date().timeIntervalSince(s) > 0.7 else {
            NSSound.beep()
            return present()
        }
        finish(p, yes)
    }
    private func finish(_ p: Pending, _ yes: Bool?) {
        guard let i = pending.firstIndex(where: { $0 === p }) else { return }
        pending.remove(at: i)
        if let yes { _ = Wire.write(p.fd, Data((yes ? "y" : "n").utf8)) }
        close(p.fd)
        for c in Islands.shared.all where c.island.toast?.owner == ObjectIdentifier(p) { c.hideToast() }
        if !pending.isEmpty { present() }
    }
}

/// The large message that shows all of what would run.
struct LongToast: View {
    @ObservedObject var island: Island
    let toast: Toast, text: String
    static func all(_ s: String) -> Int {
        s.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + 57) / 58) }
    }
    static func lines(_ s: String) -> Int { min(10, all(s)) }
    static func height(_ s: String) -> CGFloat { CGFloat(lines(s)) * 16 + 24 + 54 + 46 }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: toast.symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(toast.color).frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(toast.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if let d = toast.detail, !d.isEmpty { Text(d).font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1) }
                }
            }
            .frame(height: 50)
            ScrollView {
                Text(text).font(.system(size: 12, design: .monospaced)).lineSpacing(1.5).textSelection(.enabled).frame(
                    maxWidth: .infinity, alignment: .leading
                ).padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.card))
            HStack(spacing: 8) {
                if Self.all(text) > 10 { Text("Scroll to read all of it").font(.system(size: 12)).foregroundStyle(.orange) }
                Spacer()
                ForEach(toast.choices) { c in Pill(c.title) { island.answer(c) } }
            }
            .frame(height: 46)
        }
        .padding(.horizontal, 14).padding(.top, island.notch.height - 2)
    }
}
