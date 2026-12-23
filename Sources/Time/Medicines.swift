import SwiftUI

/// Something to take, at set times, together with a line of the daily routine, or only when it’s needed.
struct Medicine: Codable, Identifiable, Equatable {
    enum Unit: String, Codable, CaseIterable {
        case tablet, capsule, drop, puff, injection, sachet, ml
        func text(_ n: Double) -> String { "\(n.formatted()) \(rawValue)" + (n > 1 && self != .ml ? "s" : "") }
        var many: String { self == .ml ? "ml" : rawValue + "s" }
    }
    var id = UUID()
    var name: String
    /// “500 mg, with food”.
    var detail = ""
    var unit = Unit.tablet, each = 1.0
    /// Minutes after midnight.
    var times: [Int] = []
    /// 1 is Sunday. None means every day.
    var days: Set<Int> = []
    /// Lines of the daily routine it’s taken with.
    var lines: Set<UUID> = []
    /// Hours to leave between two, for something taken when it’s needed.
    var apart: Int?
    /// How many are left, if they’re counted.
    var left: Double?
    /// The first and the last day, and the minute it was added on the first one.
    var first = "", from = 0, last: String?
    /// Every time up to this day has a record.
    var settled = ""
    var warned: String?

    var amount: String { unit.text(each) }
    var about: String { detail.isEmpty ? amount : amount + ", " + detail }
}

/// One dose that was taken, skipped, or for which nothing was recorded.
struct Dose: Codable, Identifiable, Equatable {
    enum State: String, Codable { case taken, skipped, missed }
    var id = UUID()
    var medicine: UUID, day: String
    /// Which of the day’s times it belongs to. Nil when it was taken because it was needed.
    var slot: String?, due: Int?
    var state: State, at: Date, amount: Double
}

/// Remembers what to take, what was taken and how much is left. Everything stays on this Mac.
@MainActor
final class Medicines: ObservableObject {
    struct Slot: Equatable, Identifiable { let id: String, at: Int, line: UUID? }
    struct Line: Identifiable {
        let medicine: Medicine, slot: Slot, dose: Dose?
        var id: String { medicine.id.uuidString + slot.id }
    }
    static let shared = Medicines()
    let list = Saved("medicines", [Medicine]()), doses = Saved("doses", [Dose]())
    /// The one being written. It’s kept when the notch closes.
    @Published var draft: Medicine?
    // The tests set these.
    var now: () -> Date = { Date() }
    var steps: () -> [Step] = { Routine.shared.steps.value }

    private var today: String { Usage.key(now()) }
    private func day(_ n: Int, from d: Date? = nil) -> Date { Calendar.current.date(byAdding: .day, value: n, to: d ?? now())! }
    nonisolated static func date(_ key: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: key)
    }

    // MARK: what is due when
    func current(_ m: Medicine) -> Bool { m.last.map { $0 >= today } ?? true }
    var active: [Medicine] { list.value.filter(current) }
    func scheduled(_ m: Medicine) -> Bool { !m.times.isEmpty || steps().contains { m.lines.contains($0.id) } }
    /// The times on one day. Times that were already over when it was added don’t count.
    func slots(_ m: Medicine, _ d: Date) -> [Slot] {
        let k = Usage.key(d)
        guard k >= m.first, m.last.map({ k <= $0 }) ?? true else { return [] }
        let w = Calendar.current.component(.weekday, from: d)
        let own = m.days.isEmpty || m.days.contains(w) ? m.times.map { Slot(id: "\($0)", at: $0, line: nil) } : []
        let with = steps().filter { m.lines.contains($0.id) && $0.on(w) }.map { Slot(id: $0.id.uuidString, at: $0.start, line: $0.id) }
        return (own + with).filter { k > m.first || $0.at >= m.from }.sorted { $0.at < $1.at }
    }
    func dose(_ m: Medicine, _ s: Slot, _ k: String) -> Dose? {
        doses.value.last { $0.medicine == m.id && $0.slot == s.id && $0.day == k }
    }
    var lines: [Line] {
        let d = now()
        let k = today
        let known = doses.value.filter { $0.day == k }
        return active.flatMap { m in
            slots(m, d).map { s in Line(medicine: m, slot: s, dose: known.last { $0.medicine == m.id && $0.slot == s.id }) }
        }
        .sorted { ($0.slot.at, $0.medicine.name) < ($1.slot.at, $1.medicine.name) }
    }
    /// The next time after today.
    func next(_ m: Medicine) -> Date? {
        for n in 1...8 {
            let d = day(n)
            if let s = slots(m, d).first { return Calendar.current.date(bySettingHour: s.at / 60, minute: s.at % 60, second: 0, of: d) }
        }
        return nil
    }
    func latest(_ m: Medicine) -> Dose? { doses.value.filter { $0.medicine == m.id && $0.state == .taken }.max { $0.at < $1.at } }
    /// Until when to wait with the next one.
    func wait(_ m: Medicine) -> Date? {
        guard let h = m.apart, let l = latest(m) else { return nil }
        let t = l.at.addingTimeInterval(Double(h) * 3600)
        return t > now() ? t : nil
    }

    // MARK: writing it down
    private func change(_ id: UUID, _ f: (inout Medicine) -> Void) {
        guard let i = list.value.firstIndex(where: { $0.id == id }) else { return }
        var m = list.value[i]
        f(&m)
        if m != list.value[i] { list.value[i] = m }
    }
    /// Nil takes the record away again. What is left follows.
    func record(_ m: Medicine, _ s: Slot, _ state: Dose.State?, on day: String? = nil) {
        let k = day ?? today
        let old = dose(m, s, k)
        guard old?.state != state else { return }
        var all = doses.value.filter { !($0.medicine == m.id && $0.slot == s.id && $0.day == k) }
        if let state { all.append(Dose(medicine: m.id, day: k, slot: s.id, due: s.at, state: state, at: now(), amount: m.each)) }
        doses.value = all
        count(m.id, (old?.state == .taken ? old!.amount : 0) - (state == .taken ? m.each : 0))
        if let l = s.line, k == today, state == .taken { finished(l) }
        if state == .taken { warn(m.id) }
        objectWillChange.send()
    }
    /// One that was taken because it was needed.
    func take(_ m: Medicine) {
        doses.value.append(Dose(medicine: m.id, day: today, state: .taken, at: now(), amount: m.each))
        count(m.id, -m.each)
        warn(m.id)
        objectWillChange.send()
    }
    /// Puts right what an entry says.
    func correct(_ d: Dose, _ state: Dose.State?) {
        guard let i = doses.value.firstIndex(where: { $0.id == d.id }), d.state != state else { return }
        if let state { doses.value[i].state = state } else { doses.value.remove(at: i) }
        count(d.medicine, (d.state == .taken ? d.amount : 0) - (state == .taken ? d.amount : 0))
        objectWillChange.send()
    }
    private func count(_ id: UUID, _ n: Double) { if n != 0 { change(id) { m in m.left = m.left.map { max(0, $0 + n) } } } }
    func add(_ n: Double, to m: Medicine) {
        change(m.id) {
            $0.left = ($0.left ?? 0) + n
            $0.warned = nil
        }
    }

    // MARK: the daily routine
    /// What is taken with this line, to show under it.
    func with(_ s: UUID) -> String? {
        let n = active.filter { $0.lines.contains(s) }.map { "\($0.name), \($0.amount)" }
        return n.isEmpty ? nil : n.joined(separator: " and ")
    }
    /// A line that is ticked, skipped or opened again takes its medicines along.
    func follow(_ s: Step, _ mark: String?) {
        let d = now()
        for m in active where m.lines.contains(s.id) {
            guard let slot = slots(m, d).first(where: { $0.line == s.id }) else { continue }
            let have = dose(m, slot, today)
            if mark == nil { record(m, slot, nil) } else if have == nil { record(m, slot, mark == "done" ? .taken : .skipped) }
        }
    }
    private func finished(_ line: UUID) {
        guard let s = steps().first(where: { $0.id == line }) else { return }
        let d = now()
        let open = active.contains { m in
            slots(m, d).contains { $0.line == line && dose(m, $0, today)?.state != .taken }
        }
        if !open { onLine(s) }
    }
    var onLine: (Step) -> Void = { s in if Routine.shared.state(s) != "done" { Routine.shared.mark(s, "done") } }
    /// A line that is gone from the routine leaves its time behind, so nobody stops being reminded without noticing.
    func dropped(_ gone: [Step]) {
        for s in gone {
            for m in list.value where m.lines.contains(s.id) {
                change(m.id) {
                    if $0.times.isEmpty, s.days != .every { $0.days = s.days == .weekdays ? [2, 3, 4, 5, 6] : [1, 7] }
                    $0.lines.remove(s.id)
                    if !$0.times.contains(s.start) { $0.times = ($0.times + [s.start]).sorted() }
                }
                let k = today
                for i in doses.value.indices where doses.value[i].medicine == m.id && doses.value[i].slot == s.id.uuidString {
                    if doses.value[i].day == k { doses.value[i].slot = "\(s.start)" }
                }
            }
        }
    }

    // MARK: reminders
    static let mark = "md"
    /// Everything that is due and has no record. The last hours of yesterday count too, for something taken late.
    func due() -> [Due] {
        let d = now()
        let m = Clock.minute(d)
        var r: [Due] = []
        for x in active {
            for (n, late) in [(0, 0), (-1, 1440)] {
                let on = day(n)
                let k = Usage.key(on)
                for s in slots(x, on) where s.line == nil && s.at <= m + late && (n == 0 || m + late - s.at < 240) {
                    guard dose(x, s, k) == nil else { continue }
                    let named = Prefs.medicineNames
                    r.append(
                        Due(
                            id: [Self.mark, k, x.id.uuidString, s.id].joined(separator: "|"), at: s.at, end: nil,
                            text: named ? x.name : "Time for your medicine", insist: true, medicine: x.id, detail: named ? x.about : nil))
                }
            }
        }
        return r
    }
    func waiting(_ d: Due) -> Bool {
        let p = d.id.components(separatedBy: "|")
        return p.count == 4 && list.value.contains { $0.id == d.medicine }
            && !doses.value.contains { $0.medicine == d.medicine && $0.day == p[1] && $0.slot == p[3] }
    }
    func answer(_ d: Due, _ mark: String) {
        let p = d.id.components(separatedBy: "|")
        guard p.count == 4, let m = list.value.first(where: { $0.id == d.medicine }), let on = Self.date(p[1]),
            let s = slots(m, on).first(where: { $0.id == p[3] })
        else { return }
        record(m, s, mark == "done" ? .taken : .skipped, on: p[1])
    }

    // MARK: running out
    /// The day on which there isn’t enough left, by today’s plan. Nil when it isn’t counted or lasts to the end.
    func out(_ m: Medicine) -> (day: Date, n: Int)? {
        guard var left = m.left, scheduled(m) else { return nil }
        for n in 0..<400 {
            let d = day(n)
            for s in slots(m, d) where n > 0 || dose(m, s, today) == nil {
                if left < m.each { return (d, n) }
                left -= m.each
            }
        }
        return nil
    }
    func low(_ m: Medicine) -> Bool {
        guard current(m), let l = m.left else { return false }
        return scheduled(m) ? out(m).map { $0.n <= Prefs.medicineEarly } ?? false : l < m.each * 4
    }
    func rest(_ m: Medicine) -> String? {
        guard let l = m.left else { return nil }
        if l < m.each { return "None left" }
        guard low(m), let o = out(m) else { return "\(l.formatted()) left" }
        return o.n == 1 ? "Runs out tomorrow" : "Runs out in \(o.n) days"
    }
    /// Said once a day, right after one was taken, when someone is there to hear it.
    private func warn(_ id: UUID) {
        guard let m = list.value.first(where: { $0.id == id }), low(m), m.warned != today, let r = rest(m) else { return }
        change(id) { $0.warned = today }
        let t = Toast(
            symbol: "pills.fill", title: Prefs.medicineNames ? m.name : "Your medicine", detail: r, tab: .medicine,
            choices: [
                Choice(title: "Remind Me to Buy") {
                    QuickAdd.shared.save(Entry(title: "Buy \(m.name)", day: Calendar.current.date(byAdding: .day, value: 1, to: Date())))
                }
            ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { Islands.shared.show(t, for: 12) }
    }

    // MARK: the list
    func new() -> Medicine { Medicine(name: "", times: [480], first: today, from: Clock.minute(now()), settled: Usage.key(day(-1))) }
    func save(_ m: Medicine) {
        settle()
        var m = m
        m.times = Array(Set(m.times)).sorted()
        if let i = list.value.firstIndex(where: { $0.id == m.id }) {
            let old = list.value[i]
            m.settled = old.settled
            if m.left ?? 0 > old.left ?? 0 { m.warned = nil }
            let before = slots(old, now())
            list.value[i] = m
            keep(m, before)
        } else {
            list.value.append(m)
        }
        Routine.shared.update()
        objectWillChange.send()
    }
    /// A dose already taken today belongs to the nearest new time, so a changed time never asks for the same dose twice.
    private func keep(_ m: Medicine, _ before: [Slot]) {
        let k = today
        var free = slots(m, now()).filter { dose(m, $0, k) == nil }
        for s in before where !slots(m, now()).contains(where: { $0.id == s.id }) {
            guard let d = dose(m, s, k), let i = doses.value.firstIndex(where: { $0.id == d.id }),
                let n = free.min(by: { abs($0.at - s.at) < abs($1.at - s.at) })
            else { continue }
            free.removeAll { $0.id == n.id }
            doses.value[i].slot = n.id
        }
    }
    func stop(_ m: Medicine) {
        settle()
        change(m.id) { $0.last = Usage.key(day(-1)) }
        objectWillChange.send()
    }
    func resume(_ m: Medicine) {
        change(m.id) {
            $0.last = nil
            $0.first = today
            $0.from = Clock.minute(now())
            $0.settled = Usage.key(day(-1))
        }
        Routine.shared.update()
        objectWillChange.send()
    }
    func delete(_ m: Medicine) {
        list.value.removeAll { $0.id == m.id }
        doses.value.removeAll { $0.medicine == m.id }
        objectWillChange.send()
    }
    /// Gives every time that has passed without an answer a record, by the plan that was in place then.
    func settle() {
        let yesterday = day(-1)
        let end = Usage.key(yesterday)
        for m in list.value where m.settled < end {
            var n = -1
            var fresh: [Dose] = []
            while n > -400 {
                let d = day(n)
                let k = Usage.key(d)
                guard k > m.settled, k >= m.first else { break }
                for s in slots(m, d) where dose(m, s, k) == nil {
                    // A late one can still be answered for a few hours.
                    if n == -1, 1440 - s.at + Clock.minute(now()) < 240 { continue }
                    let at = Calendar.current.date(bySettingHour: s.at / 60 % 24, minute: s.at % 60, second: 0, of: d) ?? d
                    fresh.append(Dose(medicine: m.id, day: k, slot: s.id, due: s.at, state: .missed, at: at, amount: m.each))
                }
                n -= 1
            }
            if !fresh.isEmpty { doses.value += fresh }
            let open = 1440 + Clock.minute(now()) - (slots(m, yesterday).last?.at ?? 0) < 240
            change(m.id) { $0.settled = Usage.key(day(open ? -2 : -1)) }
        }
    }

    // MARK: looking back
    struct Past: Identifiable {
        let medicine: Medicine, doses: [Dose]
        var id: UUID { medicine.id }
        var planned: Int { doses.filter { $0.slot != nil }.count }
        var taken: Int { doses.filter { $0.slot != nil && $0.state == .taken }.count }
        var extra: Int { doses.filter { $0.slot == nil }.count }
        var summary: String {
            var s: [String] = []
            if planned > 0 { s.append("\(taken) of \(planned) taken") }
            if extra > 0 { s.append("\(extra) \(extra == 1 ? "time" : "times") when needed") }
            return s.isEmpty ? "Nothing recorded" : s.joined(separator: ", ")
        }
        /// How much of a day was taken. Nil where nothing was planned.
        func part(_ k: String) -> Double? {
            let d = doses.filter { $0.day == k }
            return d.isEmpty ? nil : Double(d.filter { $0.state == .taken }.count) / Double(d.count)
        }
    }
    func past(_ days: Int) -> [Past] {
        let from = Usage.key(day(1 - days))
        let by = Dictionary(grouping: doses.value.filter { $0.day >= from }, by: \.medicine)
        return list.value.filter { current($0) || by[$0.id] != nil }.map { m in
            Past(
                medicine: m,
                doses: (by[m.id] ?? []).sorted { ($0.day, $0.due ?? Clock.minute($0.at)) > ($1.day, $1.due ?? Clock.minute($1.at)) })
        }
    }
    func plan(_ m: Medicine) -> String {
        let d = m.days.isEmpty ? "every day" : m.days.sorted().map { Calendar.current.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
        var s: [String] = []
        if !m.times.isEmpty { s.append(m.times.map(Clock.show).joined(separator: " and ") + " " + d) }
        s += steps().filter { m.lines.contains($0.id) }.map { "\(Clock.show($0.start)) \($0.days.label.lowercased())" }
        return s.isEmpty ? "when needed" : s.joined(separator: ", ")
    }
}
