import CoreMediaIO
import SwiftUI

struct TerminalTab: View {
    @ObservedObject private var t = Hub.shared.terminal
    @State private var line = ""
    @State private var back = 0
    var body: some View {
        VStack(spacing: 8) {
            ScrollViewReader { r in
                ScrollView {
                    Text(t.output.isEmpty ? "Type a command below. Programs that fill the screen, such as vim, won’t work here." : t.output)
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(t.output.isEmpty ? Look.dim : .white).textSelection(
                            .enabled
                        ).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    Color.clear.frame(height: 1).id("end")
                }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card)).onChange(of: t.output) {
                    r.scrollTo("end")
                }
            }
            HStack(spacing: 8) {
                Text(t.cwd.lastPathComponent.prefix(18)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Look.dim).fixedSize()
                    .padding(.leading, 6)
                TextField("", text: $line, prompt: Text("ls").foregroundStyle(Look.dim)).textFieldStyle(.plain).font(
                    .system(size: 13, design: .monospaced)
                ).autocorrectionDisabled().accessibilityLabel("Command")
                    .onSubmit {
                        t.run(line)
                        line = ""
                        back = 0
                    }
                    .onKeyPress(.upArrow) {
                        guard back < t.history.count else { return .handled }
                        back += 1
                        line = t.history[t.history.count - back]
                        return .handled
                    }
                    .padding(.horizontal, 12).frame(height: 34).background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.card))
                if t.running { Pill("Stop") { t.stop() } }
            }
        }
    }
}

/// Runs one command at a time in your shell. Not for programs that take over the screen, such as vim.
@MainActor
final class Terminal: ObservableObject {
    @Published private(set) var output = ""
    @Published private(set) var running = false
    @Published private(set) var cwd = FileManager.default.homeDirectoryForCurrentUser
    private var process: Process?
    private(set) var history: [String] = []

    func run(_ line: String) {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard !l.isEmpty, !running else { return }
        history.append(l)
        if l == "clear" {
            output = ""
            return
        }
        append("\(cwd.lastPathComponent) % \(l)\n")
        let p = Process()
        let o = Pipe()
        let marker = "__perch_\(UUID().uuidString)__"
        p.executableURL = URL(
            fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"].flatMap {
                FileManager.default.isExecutableFile(atPath: $0) && ($0.hasSuffix("zsh") || $0.hasSuffix("bash")) ? $0 : nil
            } ?? "/bin/zsh")
        // The folder is printed last, so `cd` carries over to the next command.
        p.arguments = ["-lc", "\(l)\n__s=$?; printf '%s%s' '\(marker)' \"$PWD\"; exit $__s"]
        p.currentDirectoryURL = cwd
        p.standardOutput = o
        p.standardError = o
        p.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"
        env["PAGER"] = "cat"
        env["GIT_PAGER"] = "cat"
        p.environment = env
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if d.isEmpty {
                        h.readabilityHandler = nil
                        self?.finish(marker, p)
                    } else {
                        self?.append(Self.plain(String(decoding: d, as: UTF8.self)))
                    }
                }
            }
        }
        do {
            try p.run()
            process = p
            running = true
        } catch { append("\(error.localizedDescription)\n") }
    }
    private func finish(_ marker: String, _ p: Process) {
        if let r = output.range(of: marker, options: .backwards) {
            cwd = URL(fileURLWithPath: String(output[r.upperBound...]))
            output = String(output[..<r.lowerBound])
        }
        if !output.isEmpty, !output.hasSuffix("\n") { output += "\n" }
        process = nil
        running = false
    }
    func stop() {
        process.map {
            kill(-$0.processIdentifier, SIGINT)
            $0.interrupt()
        }
    }
    private func append(_ s: String) {
        output += s
        if output.count > 60_000 { output = String(output.suffix(50_000)) }
    }
    nonisolated static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression).replacingOccurrences(
            of: "\r\n", with: "\n")
    }
}
