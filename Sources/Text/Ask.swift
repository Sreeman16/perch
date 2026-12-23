import FoundationModels
import SwiftUI

/// Apple's own model, running on this Mac. No account or key.
@MainActor
final class Asker: ObservableObject {
    struct Turn: Identifiable {
        let id = UUID()
        let mine: Bool
        let text: String
    }
    static let shared = Asker()
    @Published var turns: [Turn] = []
    @Published var busy = false
    private var session: Any?
    static var available: Bool {
        if #available(macOS 26, *) { return SystemLanguageModel.default.availability == .available }
        return false
    }
    func ask(_ q: String, shown: String? = nil) {
        guard #available(macOS 26, *), !busy else { return }
        turns.append(Turn(mine: true, text: shown ?? q))
        busy = true
        let s =
            (session as? LanguageModelSession)
            ?? LanguageModelSession(instructions: "Answer briefly and plainly. If you are not sure, say so.")
        session = s
        Task { @MainActor in
            do { turns.append(Turn(mine: false, text: try await s.respond(to: q).content)) } catch {
                turns.append(Turn(mine: false, text: "No answer this time. Try a shorter question."))
                session = nil
            }
            busy = false
        }
    }
    func clear() {
        turns = []
        session = nil
    }
}

struct AskTab: View {
    @ObservedObject private var a = Asker.shared
    @State private var q = ""
    var body: some View {
        if !Asker.available {
            Empty(
                symbol: "sparkles", title: "Apple Intelligence isn’t available",
                detail: "Ask uses the model built into macOS 26 and later. Turn on Apple Intelligence in System Settings.")
        } else {
            VStack(spacing: 8) {
                if a.turns.isEmpty {
                    Empty(
                        symbol: "sparkles", title: "Ask Apple’s model on this Mac",
                        detail: "Nothing leaves your Mac. It’s good with short text, and can be wrong about facts.")
                } else {
                    ScrollViewReader { r in
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 6) {
                                ForEach(a.turns) { t in
                                    Text(t.text).font(.system(size: 13.5)).textSelection(.enabled).padding(.horizontal, 12).padding(
                                        .vertical, 8
                                    ).background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(t.mine ? Look.raised : Look.card)
                                    )
                                    .frame(maxWidth: .infinity, alignment: t.mine ? .trailing : .leading).id(t.id)
                                }
                            }
                        }
                        .onChange(of: a.turns.count) { if let l = a.turns.last { r.scrollTo(l.id) } }
                    }
                }
                HStack(spacing: 8) {
                    Field(prompt: a.busy ? "Thinking…" : "Ask something", text: $q) {
                        let t = q.trimmingCharacters(in: .whitespaces)
                        if !t.isEmpty, !a.busy {
                            a.ask(t)
                            q = ""
                        }
                    }
                    Pill("Tidy Copied Text") { clip("Fix the spelling and grammar of this text and return only the corrected text:\n\n") }
                    Pill("Shorten It") { clip("Summarize this text in two sentences:\n\n") }
                    if !a.turns.isEmpty { Round("trash", "Clear") { a.clear() } }
                }
            }
        }
    }
    private func clip(_ p: String) {
        guard let s = NSPasteboard.general.string(forType: .string), !s.isEmpty else { return NSSound.beep() }
        a.ask(p + s.prefix(6000), shown: String(s.prefix(300)))
    }
}
