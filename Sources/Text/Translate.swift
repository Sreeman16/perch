import SwiftUI
import Translation

struct TranslateTab: View {
    var body: some View {
        if #available(macOS 15, *) { Translator() } else { Empty(symbol: "character.bubble", title: "Translation needs macOS 15 or later") }
    }
}

@available(macOS 15, *)
struct Translator: View {
    @AppStorage("translateTo") private var to = "en"
    @State private var text = ""
    @State private var result = ""
    @State private var config: TranslationSession.Configuration?
    @State private var busy = false
    private let languages = [
        "en", "es", "fr", "de", "it", "pt", "nl", "pl", "ru", "uk", "tr", "ar", "hi", "id", "th", "vi", "ja", "ko", "zh-Hans", "zh-Hant",
    ]
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                box {
                    TextEditor(text: $text).font(.system(size: 13.5)).scrollContentBackground(.hidden).accessibilityLabel(
                        "Text to translate")
                }
                box {
                    ScrollView {
                        Text(result).font(.system(size: 13.5)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            HStack(spacing: 8) {
                Text("Translated on this Mac by Apple").font(.system(size: 12)).foregroundStyle(Look.dim)
                Spacer()
                Picker("Translate to", selection: $to) {
                    ForEach(languages, id: \.self) { l in Text(Locale.current.localizedString(forIdentifier: l) ?? l).tag(l) }
                }.labelsHidden().frame(width: 170)
                Pill(busy ? "Translating…" : "Translate") { go() }
            }
        }
        .onAppear {
            if let p = TextActions.pending {
                TextActions.pending = nil
                text = p
                go()
            }
        }
        .translationTask(config) { s in
            do {
                let r = try await s.translate(text)
                result = r.targetText
            } catch {
                result = "This couldn’t be translated. The language may need to be downloaded in System Settings, under Language & Region."
            }
            busy = false
        }
    }
    private func go() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        busy = true
        let t = Locale.Language(identifier: to)
        if config?.target == t { config?.invalidate() } else { config = .init(source: nil, target: t) }
    }
    private func box<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().padding(10).frame(maxWidth: .infinity, maxHeight: .infinity).background(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card))
    }
}
