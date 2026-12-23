import CoreMediaIO
import SwiftUI

struct TodoTab: View {
    @ObservedObject private var todos = Hub.shared.todos
    @State private var new = ""
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Field(prompt: "Add something to do", text: $new) {
                    let t = new.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty {
                        todos.value.insert(Todo(text: t), at: 0)
                        new = ""
                    }
                }
                if todos.value.contains(where: \.done) { Pill("Clear Done") { todos.value.removeAll(where: \.done) } }
            }
            if todos.value.isEmpty {
                Empty(symbol: "checkmark.circle", title: "Nothing to do")
            } else {
                Rows {
                    ForEach(todos.value) { t in
                        Row(action: { if let i = todos.value.firstIndex(where: { $0.id == t.id }) { todos.value[i].done.toggle() } }) {
                            Image(systemName: t.done ? "checkmark.circle.fill" : "circle").font(.system(size: 15)).foregroundStyle(
                                t.done ? .green : Look.dim)
                            Text(t.text).lineLimit(1).foregroundStyle(t.done ? Look.dim : .white)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }
}

struct Todo: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String, done = false
}
