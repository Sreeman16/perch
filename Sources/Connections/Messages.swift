import SwiftUI

@MainActor
enum Texting {
    static let recent = Saved("recipients", [String]())
    nonisolated static func valid(_ s: String) -> Bool {
        let t = s.filter { !" -().".contains($0) }
        return t.range(of: #"^\+?\d{5,15}$"#, options: .regularExpression) != nil
            || s.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil
    }
    /// The words travel as arguments, never as part of the script, so nothing typed can run.
    nonisolated static let script = [
        "on run a", "tell application \"Messages\"", "set s to 1st account whose service type = iMessage",
        "send (item 2 of a) to participant (item 1 of a) of s", "end tell", "end run",
    ]
    static func send(_ text: String, to: String) async -> Bool {
        let ok = await Shell.run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + [to, text]).code == 0
        if ok { recent.value = Array(([to] + recent.value.filter { $0 != to }).prefix(6)) }
        return ok
    }
}

struct MessageTab: View {
    @ObservedObject private var recent = Texting.recent
    @State private var to = ""
    @State private var text = ""
    @State private var note: String?
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Field(prompt: "Phone number or Apple Account email", text: $to)
            if !recent.value.isEmpty { HStack(spacing: 6) { ForEach(recent.value.prefix(4), id: \.self) { r in Pill(r) { to = r } } } }
            TextEditor(text: $text).font(.system(size: 14)).scrollContentBackground(.hidden).padding(10).background(
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Look.card)
            ).accessibilityLabel("Message")
            HStack {
                Text(note ?? "Sent with iMessage from your account").font(.system(size: 12)).foregroundStyle(Look.dim)
                Spacer()
                Pill(busy ? "Sending" : "Send", action: send)
            }
        }
    }
    private func send() {
        guard !busy, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard Texting.valid(to) else {
            note = "Enter a full phone number or an email address"
            return
        }
        busy = true
        let t = text
        let r = to
        Task { @MainActor in
            if await Texting.send(t, to: r) {
                note = "Handed to Messages"
                text = ""
            } else {
                note = "Messages didn’t send it. Check that you’re signed in and that Perch may control Messages."
            }
            busy = false
        }
    }
}
