import CoreMediaIO
import EventKit
import SwiftUI

struct RemindersTab: View {
    @ObservedObject private var r = Hub.shared.reminders
    @State private var new = ""
    var body: some View {
        if !r.allowed {
            Empty(symbol: "checklist", title: "Your Apple Reminders, one click away", button: "Allow Reminders") { r.ask() }
        } else {
            VStack(spacing: 8) {
                Field(prompt: "Add a reminder", text: $new) {
                    let t = new.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty {
                        r.add(t)
                        new = ""
                    }
                }
                if r.items.isEmpty {
                    Empty(symbol: "checkmark.circle", title: "All done")
                } else {
                    Rows {
                        ForEach(r.items) { i in
                            Row {
                                Button {
                                    r.complete(i)
                                } label: {
                                    Image(systemName: "circle").font(.system(size: 15)).foregroundStyle(i.color)
                                }.buttonStyle(.plain).accessibilityLabel("Complete \(i.title)")
                                Text(i.title).lineLimit(1)
                                Spacer(minLength: 8)
                                if let d = i.due {
                                    Text(d, format: .dateTime.day().month().hour().minute()).font(.system(size: 12)).foregroundStyle(
                                        d < Date() ? Look.accent : Look.dim)
                                }
                            }
                        }
                    }
                }
            }
            .onAppear { r.refresh() }
        }
    }
}

@MainActor
final class Reminders: ObservableObject {
    struct Item: Identifiable { let id: String, title: String, due: Date?, list: String, color: Color }
    @Published private(set) var items: [Item] = []
    @Published private(set) var allowed = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    private let store = EKEventStore()
    func ask() {
        if EKEventStore.authorizationStatus(for: .reminder) == .denied { return Access.open("Reminders") }
        Task { @MainActor in
            allowed = (try? await store.requestFullAccessToReminders()) ?? false
            refresh()
        }
    }
    func refresh() {
        guard allowed else { return }
        store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) { r in
            let i = (r ?? []).map {
                Item(
                    id: $0.calendarItemIdentifier, title: $0.title ?? "", due: $0.dueDateComponents.flatMap(Calendar.current.date(from:)),
                    list: $0.calendar.title, color: Color(nsColor: $0.calendar.color))
            }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.items = Array(i.prefix(100)) } }
        }
    }
    func complete(_ i: Item) {
        guard let r = store.calendarItem(withIdentifier: i.id) as? EKReminder else { return }
        r.isCompleted = true
        do {
            try store.save(r, commit: true)
            items.removeAll { $0.id == i.id }
        } catch { NSSound.beep() }
    }
    func add(_ t: String) {
        guard let c = store.defaultCalendarForNewReminders() else { return NSSound.beep() }
        let r = EKReminder(eventStore: store)
        r.title = t
        r.calendar = c
        do {
            try store.save(r, commit: true)
            refresh()
        } catch { NSSound.beep() }
    }
}
