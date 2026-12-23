import EventKit
import SwiftUI

@MainActor
final class Agenda: ObservableObject {
    struct Event: Identifiable { let id: String, title: String, start: Date, end: Date, color: Color, join: URL?, allDay: Bool }
    @Published private(set) var week: [Event] = []
    @Published private(set) var next: [Event] = []
    @Published private(set) var allowed = EKEventStore.authorizationStatus(for: .event) == .fullAccess
    private let store = EKEventStore()

    func ask() {
        if EKEventStore.authorizationStatus(for: .event) == .denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
            return
        }
        Task { @MainActor in
            allowed = (try? await store.requestFullAccessToEvents()) ?? false
            refresh()
        }
    }
    func refresh() {
        guard allowed else { return }
        let now = Date()
        let end = Calendar.current.date(byAdding: .day, value: 7, to: now)!
        week = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil)).filter { $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }.prefix(80).map {
                Event(
                    id: $0.calendarItemIdentifier + "\($0.startDate!)", title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate,
                    color: Color(nsColor: $0.calendar.color),
                    join: Self.meetingLink([$0.url?.absoluteString, $0.location, $0.notes].compactMap { $0 }.joined(separator: "\n")),
                    allDay: $0.isAllDay)
            }
        let soon = now.addingTimeInterval(2 * 86400)
        next = Array(week.filter { !$0.allDay && $0.start < soon }.prefix(3))
    }
    /// Only https links to well-known meeting services.
    nonisolated static func meetingLink(_ s: String) -> URL? {
        let hosts = [
            "zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com", "facetime.apple.com",
        ]
        let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return d?.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap(\.url).first { u in
            u.scheme == "https" && hosts.contains { u.host == $0 || u.host?.hasSuffix("." + $0) == true }
        }
    }
}

struct CalendarTab: View {
    @ObservedObject private var agenda = Hub.shared.agenda
    var body: some View {
        if !agenda.allowed {
            Empty(symbol: "calendar", title: "See the week ahead", detail: "With one click to join calls.", button: "Allow Calendar") {
                agenda.ask()
            }
        } else if agenda.week.isEmpty {
            Empty(symbol: "calendar", title: "Nothing in the next seven days")
        } else {
            let days = Dictionary(grouping: agenda.week) { Calendar.current.startOfDay(for: max($0.start, Date())) }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(days.keys.sorted(), id: \.self) { d in
                        Text(Calendar.current.isDateInToday(d) ? "Today" : d.formatted(.dateTime.weekday(.wide).day().month())).font(
                            .system(size: 12.5, weight: .semibold)
                        ).padding(.top, 4).padding(.leading, 4)
                        ForEach(days[d]!) { e in
                            Row {
                                Circle().fill(e.color).frame(width: 8, height: 8)
                                Text(e.title).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(
                                    e.allDay
                                        ? "All day"
                                        : "\(e.start.formatted(date: .omitted, time: .shortened)) to \(e.end.formatted(date: .omitted, time: .shortened))"
                                ).font(.system(size: 12)).monospacedDigit().foregroundStyle(Look.dim)
                                if let j = e.join { Pill("Join") { NSWorkspace.shared.open(j) } }
                            }
                        }
                    }
                }
            }
        }
    }
}
