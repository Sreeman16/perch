import CoreMediaIO
import SwiftUI

struct SnippetsTab: View {
    @ObservedObject private var s = Hub.shared.snippets
    @State private var trigger = ""
    @State private var text = ""
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Field(prompt: "Short code, like ;mail", text: $trigger).frame(width: 190)
                Field(prompt: "Text it turns into", text: $text, submit: add)
                Pill("Add", action: add)
            }
            if s.value.isEmpty {
                Empty(
                    symbol: "text.badge.plus", title: "Type a short code, get the full text",
                    detail: "Works in any app once Accessibility is allowed. Snippets also appear in search.")
            } else {
                Rows {
                    ForEach(s.value) { x in
                        Row(action: {
                            let b = NSPasteboard.general
                            b.clearContents()
                            b.setString(x.text, forType: .string)
                            Islands.shared.active?.flash("Copied")
                        }) {
                            Text(x.trigger).font(.system(size: 13, weight: .semibold)).frame(width: 110, alignment: .leading).lineLimit(1)
                            Text(x.text).foregroundStyle(Look.dim).lineLimit(1)
                            Spacer()
                            Round("xmark", "Remove", side: 22) {
                                s.value.removeAll { $0.id == x.id }
                                Keys.shared.update()
                            }
                        }
                    }
                }
            }
        }
    }
    private func add() {
        let t = trigger.trimmingCharacters(in: .whitespaces)
        guard t.count > 1, !text.isEmpty else { return NSSound.beep() }
        s.value.removeAll { $0.trigger == t }
        s.value.insert(Snippet(trigger: t, text: text), at: 0)
        trigger = ""
        text = ""
        Keys.shared.update()
    }
}

struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var trigger: String, text: String
}
