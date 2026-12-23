import CoreMediaIO
import SwiftUI

struct TodoTab: View {
    @ObservedObject private var todos = Hub.shared.todos
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TaskField(place: .todo)
                if todos.value.contains(where: \.done) { Pill("Clear Done") { todos.value.removeAll(where: \.done) } }
            }
            if todos.value.isEmpty {
                Empty(symbol: "checkmark.circle", title: "Nothing to do")
            } else {
                Rows {
                    ForEach(todos.value) { t in
                        Row(action: { Todo.tick(t.id) }) {
                            Image(systemName: t.done ? "checkmark.circle.fill" : "circle").font(.system(size: 15)).foregroundStyle(
                                t.done ? .green : Look.dim)
                            Text(t.text).lineLimit(1).foregroundStyle(t.done ? Look.dim : .white)
                            Spacer(minLength: 8)
                            if let w = t.when, !t.done {
                                Text(w).font(.system(size: 12)).foregroundStyle(t.late ? Look.accent : Look.dim).lineLimit(1)
                            }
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
    /// When it’s due, whether that is a time or only a day, and how it repeats.
    var due: Date?, timed: Bool?, again: Again?

    var when: String? {
        guard let due else { return nil }
        return Entry(
            title: text, day: Calendar.current.startOfDay(for: due), minute: timed == true ? Clock.minute(due) : nil, again: again
        ).when()
    }
    var late: Bool { due.map { timed == true ? $0 < Date() : $0 < Calendar.current.startOfDay(for: Date()) } ?? false }

    /// Something that repeats moves on to its next time.
    @MainActor static func tick(_ id: UUID, now: Date = Date()) {
        let t = Hub.shared.todos
        guard let i = t.value.firstIndex(where: { $0.id == id }) else { return }
        if let a = t.value[i].again, let d = t.value[i].due { t.value[i].due = a.next(d, after: now) } else { t.value[i].done.toggle() }
    }
}
