import CoreMediaIO
import SwiftUI

struct NotesTab: View {
    @ObservedObject private var notes = Hub.shared.notes
    @State private var at: UUID?
    private var index: Int { notes.value.firstIndex { $0.id == at } ?? 0 }
    var body: some View {
        HStack(spacing: 10) {
            VStack(spacing: 6) {
                Rows {
                    ForEach(notes.value) { n in
                        Button {
                            at = n.id
                        } label: {
                            Text(n.text.split(separator: "\n").first.map(String.init) ?? "New note").font(
                                .system(size: 12.5, weight: .medium)
                            ).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).frame(height: 32).background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(
                                        notes.value[index].id == n.id ? Look.raised : .clear)
                                ).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                HStack(spacing: 6) {
                    Round("plus", "New note") {
                        let n = Note(text: "")
                        notes.value.insert(n, at: 0)
                        at = n.id
                    }
                    Round("trash", "Move note to clipboard and delete") {
                        let n = notes.value[index]
                        if !n.text.isEmpty {
                            let b = NSPasteboard.general
                            b.clearContents()
                            b.setString(n.text, forType: .string)
                        }
                        notes.value.remove(at: index)
                        if notes.value.isEmpty { notes.value = [Note(text: "")] }
                        at = nil
                    }
                    Spacer()
                }
            }
            .frame(width: 170)
            TextEditor(
                text: Binding(
                    get: { notes.value[index].text },
                    set: {
                        notes.value[index].text = $0
                        notes.value[index].edited = Date()
                    })
            )
            .font(.system(size: 13.5)).scrollContentBackground(.hidden).padding(10).background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card)
            ).accessibilityLabel("Note")
        }
    }
}

struct Note: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String, edited = Date()
}
