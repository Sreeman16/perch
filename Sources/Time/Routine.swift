import SwiftUI

/// One thing that happens at the same time every day.
struct Step: Codable, Identifiable, Equatable {
    enum Days: String, Codable, CaseIterable {
        case every, weekdays, weekends
        var label: String { ["every": "Every day", "weekdays": "Weekdays", "weekends": "Weekends"][rawValue]! }
    }
    var id = UUID()
    /// Minutes after midnight.
    var start: Int, end: Int? = nil
    var text: String
    var days = Days.every
    /// Comes back every ten minutes until it’s answered.
    var insist = false
    /// In the list, without a reminder.
    var quiet = false
    /// The same thing in Todoist, and the day it was due there when the two were joined.
    var todoist: String?, linked: String?

    func on(_ weekday: Int) -> Bool { days == .every || (days == .weekends) == (weekday == 1 || weekday == 7) }

    /// “Stand up every hour” inside something that lasts a while: how often, and what to say.
    var nudge: (every: Int, text: String)? {
        guard end != nil else { return nil }
        for s in sentences {
            guard let r = s.range(of: Self.often, options: [.regularExpression, .caseInsensitive]) else { continue }
            let n = Int(s[r].filter(\.isNumber)) ?? 1
            let m = s[r].lowercased().contains("min") ? n : n * 60
            let t = s.replacingCharacters(in: r, with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            if (5...720).contains(m), !t.isEmpty { return (m, t) }
        }
        return nil
    }
    private static let often = "\\bevery ([0-9]{1,3} ?)?(hours?|minutes?|mins?)\\b"
    private var sentences: [String] {
        text.components(separatedBy: ". ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .")) }.filter { !$0.isEmpty }
    }
    /// The text without the part that is said on its own.
    var title: String {
        let s = sentences
        let rest = nudge == nil ? s : s.filter { $0.range(of: Self.often, options: [.regularExpression, .caseInsensitive]) == nil }
        return (rest.isEmpty ? s : rest).joined(separator: ". ")
    }
    var time: String { end.map { "\(Clock.show(start)) – \(Clock.show($0))" } ?? Clock.show(start) }
}

/// Times of day as minutes after midnight.
enum Clock {
    static func show(_ m: Int) -> String {
        let d = Calendar.current.date(bySettingHour: m / 60 % 24, minute: m % 60, second: 0, of: Date()) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }
    static func write(_ m: Int) -> String { "\((m / 60 + 11) % 12 + 1):\(String(format: "%02d", m % 60)) \(m < 720 ? "am" : "pm")" }
    static func minute(_ d: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return c.hour! * 60 + c.minute!
    }
}

/// The list as plain text, one line for each thing, so it can be pasted from anywhere and edited in one go.
enum RoutineText {
    private static let time = "([0-9]{1,2})(?:[.:]([0-9]{2}))? ?([ap]\\.?m\\.?)?"
    private static let line = try! NSRegularExpression(
        pattern: "^\\W*?\(time)(?: ?(?:-|–|—|to) ?\(time))?(?![0-9]|:[0-9])[\\s|:,–—\\-]*(.*?)[\\s|]*$", options: .caseInsensitive)

    /// What could be read, and the lines that couldn’t.
    static func read(_ s: String) -> (steps: [Step], bad: [String]) {
        var steps: [Step] = []
        var bad: [String] = []
        var waiting: (Int, Int?, String)?
        for (n, raw) in s.components(separatedBy: .newlines).enumerated() {
            let l = raw.replacingOccurrences(of: "\u{a0}", with: " ").replacingOccurrences(of: "\u{202f}", with: " ")
                .trimmingCharacters(in: .whitespaces)
            if l.isEmpty { continue }
            if let w = waiting {  // the time stood on a line of its own
                waiting = nil
                if range(l) == nil {
                    steps.append(make(w.0, w.1, l))
                    continue
                }
                bad.append(w.2)
            }
            guard let r = range(l) else {
                if n > 0 || l.contains(where: \.isNumber) { bad.append(l) }  // the first line can be a heading
                continue
            }
            if r.text.isEmpty { waiting = (r.start, r.end, l) } else { steps.append(make(r.start, r.end, r.text)) }
        }
        if let w = waiting { bad.append(w.2) }
        return (steps.sorted { $0.start < $1.start }, bad)
    }
    private static func range(_ l: String) -> (start: Int, end: Int?, text: String)? {
        guard let m = line.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) else { return nil }
        func g(_ i: Int) -> String? { Range(m.range(at: i), in: l).map { String(l[$0]) } }
        func half(_ i: Int) -> Bool? { g(i).map { $0.lowercased().hasPrefix("p") } }
        // A lone number, as in “2 eggs”, isn’t a time.
        guard g(2) != nil || half(3) != nil || g(4) != nil && (g(5) != nil || half(6) != nil) else { return nil }
        func minutes(_ h: String?, _ m: String?, _ pm: Bool?) -> Int? {
            guard var x = h.flatMap(Int.init), let y = m.map(Int.init) ?? 0, y < 60 else { return nil }
            if let pm {
                guard (1...12).contains(x) else { return nil }
                x = x % 12 + (pm ? 12 : 0)
            }
            return x < 24 ? x * 60 + y : nil
        }
        let last = minutes(g(4), g(5), half(6))
        if g(4) != nil, last == nil { return nil }
        // “9:15 – 10:00 am” names the half of the day once. “10:30 – 1:00 pm” starts before noon.
        var first = minutes(g(1), g(2), half(3) ?? half(6))
        if half(3) == nil, half(6) == true, let f = first, let e = last, f > e { first = f - 720 }
        guard let first, last.map({ $0 > first }) ?? true else { return nil }
        return (first, last, g(7) ?? "")
    }
    private static let marks: [(String, WritableKeyPath<Step, Bool>)] = [("keep reminding", \.insist), ("quiet", \.quiet)]
    private static func make(_ a: Int, _ b: Int?, _ t: String) -> Step {
        var s = Step(start: a, end: b, text: t)
        func take(_ w: String) -> Bool {
            guard let r = s.text.range(of: "(\(w))", options: .caseInsensitive) else { return false }
            s.text = s.text.replacingCharacters(in: r, with: "").trimmingCharacters(in: .whitespaces)
            return true
        }
        for (w, k) in marks where take(w) { s[keyPath: k] = true }
        for d in [Step.Days.weekdays, .weekends] where take(d.rawValue) { s.days = d }
        return s
    }
    static func write(_ steps: [Step]) -> String {
        steps.map { s in
            var l = Clock.write(s.start) + (s.end.map { " – " + Clock.write($0) } ?? "") + "  " + s.text
            if s.days != .every { l += " (\(s.days.rawValue))" }
            for (w, k) in marks where s[keyPath: k] { l += " (\(w))" }
            return l
        }.joined(separator: "\n")
    }
    /// Keeps what an edited line already had: its ticks and its place in Todoist.
    static func merge(_ new: [Step], into old: [Step]) -> [Step] {
        var left = old
        var out = new
        func adopt(_ same: (Step, Step) -> Bool) {
            for i in out.indices where !old.contains(where: { $0.id == out[i].id }) {
                guard let j = left.firstIndex(where: { same($0, out[i]) }) else { continue }
                let o = left.remove(at: j)
                out[i].id = o.id
                out[i].todoist = o.todoist
                out[i].linked = o.linked
            }
        }
        adopt { $0.text == $1.text && $0.start == $1.start }
        adopt { $0.text == $1.text }
        adopt { $0.start == $1.start }
        return out
    }
}

/// Something to say now.
struct Due: Identifiable, Equatable {
    let id: String, at: Int, end: Int?, text: String
    var step: UUID?, task: String?
    var insist = false, nudge = false
    /// A medicine, or something on the To-Do list with a time.
    var medicine: UUID?, todo: UUID?
    /// What to say under it: “1 tablet, with food”.
    var detail: String?
    var symbol: String { medicine != nil ? "pills.fill" : Self.symbol(text) }
    static func symbol(_ s: String) -> String {
        let t = " " + s.lowercased()
        let known: [(String, [String])] = [
            ("bed.double.fill", [" sleep", " bedtime"]), ("sun.max.fill", [" wake"]),
            ("pills.fill", [" tablet", " pill", " capsule", " medicine", " vitamin", " stomach", " dose", " mg"]),
            ("fork.knife", [" breakfast", " lunch", " dinner", " snack", " food", " eat"]),
            ("dumbbell.fill", [" gym", " workout", " exercise"]), ("figure.walk", [" walk", " steps"]),
            ("person.2.fill", [" standup", " meeting", " call"]), ("figure.stand", [" stand up", " stretch"]),
            ("envelope.fill", [" email", " inbox", " plan"]), ("drop.fill", [" water", " drink"]), ("laptopcomputer", [" work"]),
        ]
        // The earliest word decides: “Breakfast, then …” is about breakfast.
        let found = known.compactMap { k in k.1.compactMap { t.range(of: $0)?.lowerBound }.min().map { (k.0, $0) } }
        return found.min { $0.1 < $1.1 }?.0 ?? "checkmark"
    }
}

/// Keeps the day’s list and says when each thing is due.
@MainActor
final class Routine: ObservableObject {
    struct Day: Codable, Equatable {
        /// “done” or “skipped”.
        var marks: [String: String] = [:]
        var said: Set<String> = []
        var later: [String: Date] = [:]
        /// Already ticked in Todoist, so a day there is never skipped by ticking twice.
        var sent: Set<String> = []
        var of = 0
    }
    static let shared = Routine()
    var medicines = Medicines.shared
    let steps = Saved("routine", [Step]()), days = Saved("routinedays", [String: Day]())
    /// What the reminder on screen is about.
    @Published private(set) var card: [Due] = []
    @Published var note: String?
    @Published private(set) var sending = false
    // The tests set the time and whether anyone is here.
    var now: () -> Date = { Date() }
    var here: () -> Bool = { Routine.unlocked }
    var idle: () -> Double = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    static let stays = 60.0
    nonisolated static let again = 10.0
    private var timer: Timer?, last: Date?, shown = 0.0, since = Date.distantPast, asked = Date.distantPast
    private var tries: [String: Int] = [:]

    nonisolated static var unlocked: Bool {
        let s = CGSessionCopyCurrentDictionary() as? [String: Any]
        return s?["CGSSessionScreenIsLocked"] as? Bool != true && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }

    // MARK: the day
    var key: String { Usage.key(now()) }
    var today: Day {
        get { days.value[key] ?? Day() }
        set { days.value[key] = newValue }
    }
    var list: [Step] {
        let w = Calendar.current.component(.weekday, from: now())
        return steps.value.filter { $0.on(w) }
    }
    func state(_ s: Step) -> String? { today.marks[s.id.uuidString] }
    var done: Int { list.filter { state($0) == "done" }.count }
    /// What is going on now or comes next.
    var next: Step? {
        let m = Clock.minute(now())
        return list.first { s in state(s) != "skipped" && s.end.map { s.start <= m && m < $0 } ?? false }
            ?? list.first { $0.start > m && state($0) == nil }
    }
    /// How much of each of the last seven days was done. Nil where there was no list.
    var week: [(day: Date, part: Double?)] {
        (0..<7).reversed().map { n in
            let d = Calendar.current.date(byAdding: .day, value: -n, to: now())!
            guard let x = days.value[Usage.key(d)], x.of > 0 else { return (d, nil) }
            return (d, min(1, Double(x.marks.values.filter { $0 == "done" }.count) / Double(x.of)))
        }
    }
    private func change(_ f: (inout Day) -> Void) {
        var d = today
        f(&d)
        d.of = list.count
        if d != today { today = d }
        objectWillChange.send()
    }

    func save(_ new: [Step]) {
        let old = steps.value
        let fresh = RoutineText.merge(new, into: old)
        medicines.settle()
        steps.value = fresh
        medicines.dropped(old.filter { o in !fresh.contains { $0.id == o.id } })
        // What is already over today shouldn’t all be announced the moment a list is added.
        let m = Clock.minute(now())
        change { d in
            for s in fresh where s.start < m && old.first(where: { $0.id == s.id })?.start != s.start { d.said.insert(s.id.uuidString) }
            for s in fresh where s.start >= m && old.first(where: { $0.id == s.id }).map({ $0.start != s.start }) ?? false {
                d.said.remove(s.id.uuidString)
            }
        }
        update()
        let moved = fresh.filter { s in
            s.todoist != nil && old.first { $0.id == s.id }.map { $0.start != s.start || $0.text != s.text || $0.days != s.days } ?? false
        }
        let gone = old.contains { o in o.todoist != nil && !fresh.contains { $0.id == o.id } }
        note = gone ? "What you removed here is still in Todoist" : nil
        if !moved.isEmpty { Task { @MainActor in await resend(moved) } }
    }
    func set(_ s: Step, _ f: (inout Step) -> Void) {
        var all = steps.value
        guard let i = all.firstIndex(where: { $0.id == s.id }) else { return }
        f(&all[i])
        save(all)
    }

    // MARK: ticking
    func mark(_ s: Step, _ m: String?) {
        change {
            $0.marks[s.id.uuidString] = m
            $0.later[s.id.uuidString] = nil
        }
        medicines.follow(s, m)
        card.removeAll { $0.step == s.id && !$0.nudge }
        if card.isEmpty { takeDown() }
        if m == "done", s.todoist != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.push() } }
    }
    /// A click meant for something else can land here just as the reminder appears.
    var ready: Bool { Date().timeIntervalSince(since) > 0.5 }
    func answer(_ d: [Due], _ m: String) {
        for x in d {
            if x.nudge { continue }
            if let s = steps.value.first(where: { $0.id == x.step }) { mark(s, m) }
            if x.medicine != nil { medicines.answer(x, m) }
            if m == "done", let t = x.todo { Todo.tick(t, now: now()) }
            if m == "done", let t = Todoist.shared.items.first(where: { $0.id == x.task }) { Todoist.shared.complete(t) }
        }
        remove(d)
    }
    func later(_ d: [Due], minutes: Double = Routine.again) {
        change { t in
            for x in d {
                t.later[x.id] = now().addingTimeInterval(minutes * 60)
                t.said.remove(x.id)
            }
        }
        remove(d)
    }
    private func remove(_ d: [Due]) {
        card.removeAll { c in d.contains { $0.id == c.id } }
        if card.isEmpty { takeDown() } else { show() }
    }
    /// Esc, or no answer. Whatever has to be answered comes back.
    func putAway() {
        let back = card.filter { $0.insist && tries[$0.id, default: 0] < 6 }
        back.forEach { tries[$0.id, default: 0] += 1 }
        card = []
        if !back.isEmpty { later(back) }
        takeDown()
    }

    // MARK: saying it
    func update() {
        timer?.invalidate()
        timer = nil
        let cut = Usage.key(now().addingTimeInterval(-40 * 86400))
        if days.value.keys.contains(where: { $0 < cut }) { days.value = days.value.filter { $0.key >= cut } }
        guard
            !steps.value.isEmpty || !medicines.list.value.isEmpty || Hub.shared.todos.value.contains(where: { $0.timed == true })
                || Todoist.shared.on && Prefs.todoistRemind || !card.isEmpty
        else { return }
        let every = card.isEmpty ? 5.0 : 1
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = every / 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func due() -> [Due] {
        let d = now()
        let m = Clock.minute(d)
        let t = today
        func ready(_ id: String) -> Bool { t.later[id].map { $0 <= d } ?? !t.said.contains(id) }
        var r: [Due] = []
        for s in list where !s.quiet && t.marks[s.id.uuidString] != "skipped" {
            let id = s.id.uuidString
            if s.start <= m, t.marks[id] == nil, ready(id) {
                r.append(
                    Due(
                        id: id, at: s.start, end: s.end, text: s.title, step: s.id, insist: s.insist,
                        detail: Prefs.medicineNames ? medicines.with(s.id) : nil))
            }
            if let n = s.nudge, let e = s.end {
                // Only the one that is due now. “Stand up” from an hour ago helps nobody.
                for at in stride(from: s.start + n.every, to: e, by: n.every) where at <= m && m - at < 15 && ready("\(id)@\(at)") {
                    r.append(Due(id: "\(id)@\(at)", at: at, end: nil, text: n.text, step: s.id, nudge: true))
                }
            }
        }
        r += medicines.due().filter { ready($0.id) }
        for i in Hub.shared.todos.value where i.timed == true && !i.done {
            guard let x = i.due, x <= d, Usage.key(x) == key else { continue }
            let id = "to\(i.id.uuidString)@\(Int(x.timeIntervalSince1970))"
            if ready(id) { r.append(Due(id: id, at: Clock.minute(x), end: nil, text: i.text, insist: true, todo: i.id)) }
        }
        if Prefs.todoistRemind {
            let mine = Set(steps.value.compactMap(\.todoist))
            for i in Todoist.shared.items where i.due == key && !mine.contains(i.id) {
                guard let at = i.at, at <= m, ready("td" + i.id) else { continue }
                r.append(Due(id: "td" + i.id, at: at, end: nil, text: i.title, task: i.id))
            }
        }
        return r.sorted { $0.at < $1.at }
    }
    func tick() {
        let d = now()
        let passed = last.map { min(5, max(0, d.timeIntervalSince($0))) } ?? 0
        last = d
        if d.timeIntervalSince(asked) > 300 {
            asked = d
            if Todoist.shared.on { Todoist.shared.refresh() }
        }
        medicines.settle()
        guard here() else {
            // Locked or asleep: it’s said when someone is back.
            if !card.isEmpty {
                let c = card
                card = []
                change { t in c.forEach { t.said.remove($0.id) } }
                takeDown()
            }
            return
        }
        let all = due()
        // What was answered somewhere else doesn’t stay on screen.
        let over = card.filter { c in
            c.medicine != nil && !medicines.waiting(c) || c.todo != nil && !Hub.shared.todos.value.contains { $0.id == c.todo && !$0.done }
        }
        if !over.isEmpty { remove(over) }
        let new = all.filter { n in !card.contains { $0.id == n.id } }
        if !new.isEmpty {
            change { t in
                for n in new {
                    t.said.insert(n.id)
                    t.later[n.id] = nil
                }
            }
            card += new
            shown = 0
            since = Date()
            if Prefs.routineSound { NSSound(named: "Glass")?.play() }
            update()
        }
        guard !card.isEmpty else { return }
        // Opening the list is an answer too.
        let open = Set(Islands.shared.all.filter(\.opened).map(\.island.tab))
        if open.contains(.routine) && card.contains(where: { $0.medicine == nil })
            || open.contains(.medicine) && card.contains(where: { $0.medicine != nil })
        {
            return putAway()
        }
        // The time only runs while someone is using the Mac.
        if idle() < 30 { shown += passed }
        if shown > Self.stays { putAway() } else { show() }
    }
    private func show() {
        let i = Islands.shared
        if let c = i.all.first(where: { $0.island.mode == .toast && !($0.island.toast?.due.isEmpty ?? true) }) {
            if c.island.toast?.due != card { c.show(toast, for: 7200) }
            return
        }
        guard let c = i.active else { return }
        // Never in place of a question, and it waits while the notch is open.
        guard c.island.mode == .closed || c.island.mode == .peek else { return }
        if Prefs.routineOver { c.lift() }
        c.show(toast, for: 7200)
        since = Date()
    }
    private var toast: Toast {
        Toast(
            symbol: "bell.fill", title: card.map(\.text).joined(separator: ", "),
            tab: card.allSatisfy { $0.medicine != nil } ? .medicine : .routine, due: card)
    }
    private func takeDown() {
        for c in Islands.shared.all where !(c.island.toast?.due.isEmpty ?? true) { c.hideToast() }
        shown = 0
        update()
        Escape.refresh()
    }
    var onScreen: Bool { Islands.shared.all.contains { $0.island.mode == .toast && !($0.island.toast?.due.isEmpty ?? true) } }
    /// For Settings and the live check.
    func sample() {
        let m = Clock.minute(now())
        card = [Due(id: "sample", at: m, end: nil, text: "This is how a reminder looks")]
        shown = 0
        since = Date()
        update()
        show()
        Escape.refresh()
    }

    // MARK: Todoist
    var unsent: Int { steps.value.filter { $0.todoist == nil }.count }
    /// Puts each thing in Todoist as a repeating task. Ones that are already there are joined instead of added again.
    func addToTodoist() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        let t = Todoist.shared
        guard let have = await t.all() else { return note = t.note ?? "Couldn’t reach Todoist" }
        var taken = Set(steps.value.compactMap(\.todoist))
        let project = await t.project("Daily Routine")
        for s in steps.value where s.todoist == nil {
            var got = have.first { $0.repeats && !taken.contains($0.id) && Self.plain($0.title) == Self.plain(s.text) }
            if got == nil { got = await t.create(s, project) }
            guard let got else {
                note = (t.note ?? "Todoist didn’t take “\(s.title)”") + ". Try again to add the rest."
                return
            }
            taken.insert(got.id)
            join(s.id, got)
        }
        note = nil
        t.refresh()
    }
    nonisolated static func plain(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
    private func join(_ id: UUID, _ i: Todoist.Item) {
        guard let n = steps.value.firstIndex(where: { $0.id == id }) else { return }
        steps.value[n].todoist = i.id
        steps.value[n].linked = i.due
    }
    private func resend(_ s: [Step]) async {
        for x in s {
            if let i = await Todoist.shared.change(x) { join(x.id, i) } else { note = "Todoist still has the old time for “\(x.title)”" }
        }
    }
    /// Ticks in Todoist what was ticked here.
    func push() {
        guard Todoist.shared.on else { return }
        let day = key
        let all = list.filter { $0.todoist != nil && state($0) == "done" && !today.sent.contains($0.id.uuidString) }
        guard !all.isEmpty else { return }
        all.forEach { s in change { $0.sent.insert(s.id.uuidString) } }
        Task { @MainActor in
            for s in all where !(await Todoist.shared.finish(s.todoist!, on: day)) {
                days.value[day]?.sent.remove(s.id.uuidString)
            }
        }
    }
    /// Ticks here what was ticked in Todoist: a repeating task that is finished moves on to a later day.
    func hear(_ items: [Todoist.Item]) {
        let day = key
        for s in list where state(s) == nil {
            guard let i = items.first(where: { $0.id == s.todoist }), let to = i.due, to > day, to > (s.linked ?? "") else { continue }
            change {
                $0.marks[s.id.uuidString] = "done"
                $0.sent.insert(s.id.uuidString)
            }
            medicines.follow(s, "done")
            card.removeAll { $0.step == s.id && !$0.nudge }
            if card.isEmpty { takeDown() }
        }
        push()
    }
}
