import EventKit

/// How often something comes back.
struct Again: Codable, Equatable {
    enum Unit: String, Codable { case day, week, month, year }
    var unit: Unit, every = 1
    /// Days of the week, 1 is Sunday.
    var on: Set<Int> = []

    /// In words Todoist understands as well.
    var words: String {
        if on == [2, 3, 4, 5, 6] { return "every weekday" }
        if !on.isEmpty {
            let n = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
            return "every " + on.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }.map { n[$0 - 1] }.joined(separator: ", ")
        }
        return every == 1 ? "every \(unit.rawValue)" : "every \(every) \(unit.rawValue)s"
    }
    var label: String {
        guard !on.isEmpty, on != [2, 3, 4, 5, 6] else { return words.prefix(1).uppercased() + words.dropFirst() }
        return "Every "
            + on.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }.map { Calendar.current.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
    }
    func fits(_ d: Date) -> Bool { on.isEmpty || on.contains(Calendar.current.component(.weekday, from: d)) }
    /// The first time after `d` that is still ahead of `now`.
    func next(_ d: Date, after now: Date) -> Date {
        let c = Calendar.current
        var n = 0
        var r = d
        repeat {
            n += 1
            if on.isEmpty {
                let u: Calendar.Component = [.day: .day, .week: .weekOfYear, .month: .month, .year: .year][unit]!
                r = c.date(byAdding: u, value: every * n, to: d)!
            } else {
                r = c.date(byAdding: .day, value: n, to: d)!
            }
        } while (r <= now || !fits(r)) && n < 5000
        return r
    }
    var rule: EKRecurrenceRule {
        let f: EKRecurrenceFrequency = [.day: .daily, .week: .weekly, .month: .monthly, .year: .yearly][on.isEmpty ? unit : .week]!
        return EKRecurrenceRule(
            recurrenceWith: f, interval: every, daysOfTheWeek: on.isEmpty ? nil : on.sorted().map { .init(EKWeekday(rawValue: $0)!) },
            daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil)
    }
}

/// Something to do, as it was typed: “Call the bank tomorrow 4pm”.
struct Entry: Equatable {
    var title: String
    /// Midnight of the day.
    var day: Date?
    var minute: Int?
    var again: Again?
    /// 1 to 4, as in Todoist. 4 is the most urgent.
    var urgent = 1
    var list: String?

    var date: Date? {
        day.map { d in minute.flatMap { Calendar.current.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: d) } ?? d }
    }
    /// “Tomorrow, 4:00 PM”.
    func when(_ now: Date = Date()) -> String? {
        guard let day else { return nil }
        let c = Calendar.current
        let n = c.dateComponents([.day], from: c.startOfDay(for: now), to: day).day!
        let far = c.component(.year, from: day) != c.component(.year, from: now)
        let d =
            n == 0
            ? "Today"
            : n == 1
                ? "Tomorrow"
                : far ? day.formatted(.dateTime.day().month(.wide).year()) : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return ([d] + (minute.map { [Clock.show($0)] } ?? []) + (again.map { [$0.label] } ?? [])).joined(separator: ", ")
    }
}

/// Finds the date, time and repetition in a sentence. English only; anything it doesn’t know stays in the text.
enum When {
    private static let gap: Character = "\u{1}"
    private static let days: [(String, Int)] = [
        ("sunday", 1), ("monday", 2), ("tuesday", 3), ("wednesday", 4), ("thursday", 5), ("friday", 6), ("saturday", 7), ("sun", 1),
        ("mon", 2), ("tues", 3), ("tue", 3), ("wed", 4), ("thurs", 5), ("thur", 5), ("thu", 5), ("fri", 6), ("sat", 7),
    ]
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let anyDay = "(?:" + days.map(\.0).joined(separator: "|") + ")"
    private static let anyMonth =
        "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
    private static func weekday(_ s: String) -> Int { days.first { s.lowercased().hasPrefix($0.0) }!.1 }
    private static func month(_ s: String) -> Int { months.firstIndex(of: String(s.lowercased().prefix(3)))! + 1 }

    static func read(_ text: String, now: Date = Date()) -> Entry {
        let c = Calendar.current
        let today = c.startOfDay(for: now)
        var s = text.replacingOccurrences(of: "\u{202f}", with: " ").replacingOccurrences(of: "\u{a0}", with: " ")
        // What stands in quotes is taken as it is.
        var kept: [String] = []
        while let r = s.range(of: "[\"“][^\"”]+[\"”]", options: .regularExpression) {
            kept.append(String(s[r]))
            s.replaceSubrange(r, with: "\u{2}")
        }
        /// Cuts the first match out of the text and returns its parts.
        func cut(_ p: String) -> [String?]? {
            let x = try! NSRegularExpression(pattern: p, options: .caseInsensitive)
            guard let m = x.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            let g = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
            s.replaceSubrange(Range(m.range, in: s)!, with: " \(gap) ")
            return g
        }
        func add(_ u: Calendar.Component, _ n: Int) -> Date { c.date(byAdding: u, value: n, to: today)! }
        let start = "(?<![\\w$€£.,:/#-])"
        let end = "(?![\\w%/:-]|[.,]\\d)"
        var e = Entry(title: text.trimmingCharacters(in: .whitespaces))
        if let r = s.range(of: "^\\s*(please )?remind me (to |about |that )?", options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r)
        }
        if let g = cut("(?<!\\S)#([\\p{L}\\p{N}_-]*\\p{L}[\\p{L}\\p{N}_-]*)") { e.list = g[1] }

        // How often
        if let g = cut("\(start)every (\(anyDay)s?(?:(?:,? and |, ?| & | )\(anyDay)s?)*)\(end)") {
            let w = g[1]!.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty && $0 != "and" }
            e.again = Again(unit: .week, on: Set(w.map(weekday)))
        } else if let g = cut("\(start)every (weekday|workday|working day|weekend)s?\(end)") {
            e.again = Again(unit: .week, on: g[1]!.lowercased() == "weekend" ? [1, 7] : [2, 3, 4, 5, 6])
        } else if let g = cut("\(start)every (?:(other|[1-9]\\d?) )?(day|week|month|year)s?\(end)") {
            let n = g[1].map { Int($0) ?? 2 } ?? 1
            e.again = Again(unit: .init(rawValue: g[2]!.lowercased())!, every: n)
        } else if let g = cut("\(start)every (morning|afternoon|evening|night)\(end)") {
            e.again = Again(unit: .day)
            e.minute = part(g[1]!)
        }

        // The time
        var half: Bool?  // “tonight at 9” is in the evening
        let prefix = "\(start)(?:(?:at|by|from|@) ?)?"
        let word = "(?:today|tonight|tomorrow|tmrw|tmr|every|next|this|on|in the|\(anyDay))\\b"
        func minutes(_ h: String?, _ m: String?, _ ap: String?) -> Int? {
            guard var x = h.flatMap(Int.init), let y = m.map(Int.init) ?? 0, y < 60 else { return nil }
            if let ap {
                guard (1...12).contains(x) else { return nil }
                x = x % 12 + (ap.lowercased().hasPrefix("p") ? 12 : 0)
            }
            return x < 24 ? x * 60 + y : nil
        }
        func evening(_ m: Int) -> Int { m < 720 && (half == true || half == nil && m < 480 && m >= 60) ? m + 720 : m }
        var soon: Date?
        if let g = cut("\(start)in (an?|half an|\\d{1,3}) ?(minutes?|mins?|hours?|hrs?|h|m)\(end)") {
            let n = Int(g[1]!).map(Double.init) ?? (g[1]!.lowercased().hasPrefix("half") ? 0.5 : 1)
            soon = now.addingTimeInterval(n * (g[2]!.lowercased().hasPrefix("m") ? 60 : 3600))
        } else {
            let dayWord = s.range(of: "\\b(tonight|evening|night)\\b", options: [.regularExpression, .caseInsensitive]) != nil
            if dayWord {
                half = true
            } else if s.range(of: "\\bmorning\\b", options: [.regularExpression, .caseInsensitive]) != nil {
                half = false
            }
            let ap = "([ap]\\.?m\\.?)(?!\\w)"
            if let g = cut("\(prefix)(\\d{1,2})(?:[.:](\\d{2}))? ?(?:-|–|to) ?\\d{1,2}(?:[.:]\\d{2})? ?\(ap)") {
                e.minute = minutes(g[1], g[2], g[3])
            } else if let g = cut("\(prefix)(\\d{1,2})(?:[.:](\\d{2}))? ?\(ap)") {
                e.minute = minutes(g[1], g[2], g[3])
            } else if let g = cut("\(prefix)([01]?\\d|2[0-3]):([0-5]\\d)\(end)") {
                e.minute = minutes(g[1], g[2], nil).map { g[1]!.count == 2 ? $0 : evening($0) }
            } else if let g = cut("\(start)(?:at|@) ?(\\d{1,2})(?:[.](\\d{2}))?(?=\\s*(?:$|[\(gap),.!]|\(word)))") {
                e.minute = minutes(g[1], g[2], nil).map(evening)
            } else if let g = cut("(?<=\\b(?:today|tonight|tomorrow|tmrw|tmr|\(anyDay)) )(?:at|@) ?(\\d{1,2})\(end)") {
                e.minute = minutes(g[1], nil, nil).map(evening)
            } else if cut("\(start)(?:at |by )?(?:noon|midday)\(end)") != nil {
                e.minute = 720
            } else if cut("\(start)(?:at |by )?midnight\(end)") != nil {
                e.minute = 1439
            }
        }

        // The day
        func future(_ m: Int, _ d: Int, _ y: Int?) -> Date? {
            let year = c.component(.year, from: now)
            func make(_ y: Int) -> Date? {
                let x = DateComponents(year: y, month: m, day: d)
                guard let r = c.date(from: x), c.component(.day, from: r) == d else { return nil }
                return r
            }
            if let y { return make(y < 100 ? y + 2000 : y) }
            guard let r = make(year) ?? make(year + 1) else { return nil }
            return r < today ? make(year + 1) : r
        }
        let at = "\(start)(?:(?:on|by|for) (?:the )?)?"
        let sh = "(?=\\s*(?:$|\(gap)))"  // “sun” on its own could be the sun
        if let x = soon {
            e.day = c.startOfDay(for: x)
            e.minute = Clock.minute(x)
        } else if cut("\(start)(?:the )?day after tomorrow\(end)") != nil {
            e.day = add(.day, 2)
        } else if let g = cut("\(at)(?:tomorrow|tmrw|tmr)(?: (morning|afternoon|evening|night))?\(end)") {
            e.day = add(.day, 1)
            e.minute = e.minute ?? g[1].map(part)
        } else if cut("\(start)tonight\(end)") != nil {
            e.day = today
            e.minute = e.minute ?? 1200
        } else if let g = cut("\(start)this (morning|afternoon|evening)\(end)") {
            e.day = today
            e.minute = e.minute ?? part(g[1]!)
        } else if cut("\(at)today\(end)") != nil {
            e.day = today
        } else if let g = cut("\(start)in (an?|\\d{1,3}) (day|week|month|year)s?\(end)") {
            let n = Int(g[1]!) ?? 1
            e.day = add(["day": Calendar.Component.day, "week": .weekOfYear, "month": .month, "year": .year][g[2]!.lowercased()]!, n)
        } else if let g = cut("\(at)(\\d{4})-(\\d{2})-(\\d{2})\(end)") {
            e.day = future(Int(g[2]!)!, Int(g[3]!)!, Int(g[1]!)!)
        } else if let g = cut("\(at)(\\d{1,2})(?:st|nd|rd|th)?(?: of)? \(anyMonth)(?:,? (\\d{4}))?\(end)") {
            e.day = future(month(g[2]!), Int(g[1]!)!, g[3].flatMap(Int.init))
        } else if let g = cut("\(at)\(anyMonth)\\.? (\\d{1,2})(?:st|nd|rd|th)?(?:,? (\\d{4}))?\(end)") {
            e.day = future(month(g[1]!), Int(g[2]!)!, g[3].flatMap(Int.init))
        } else if let g = cut("(?<![\\w/])(?:on|by) (\\d{1,2})[/.](\\d{1,2})(?:[/.](\\d{4}|\\d{2}))?\(end)")
            ?? cut("(?<![\\w/])(\\d{1,2})[/.](\\d{1,2})[/.](\\d{4})\(end)")
        {
            let a = Int(g[1]!)!
            let b = Int(g[2]!)!
            let first = (DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "").first == "M"
            let (m, d) = first && a <= 12 || b > 12 ? (a, b) : (b, a)
            if (1...12).contains(m) { e.day = future(m, d, g[3].flatMap(Int.init)) }
        } else if let g = cut("\(start)on the (\\d{1,2})(?:st|nd|rd|th)\(end)") {
            let d = Int(g[1]!)!
            e.day =
                (0..<12).lazy.compactMap { n -> Date? in
                    var x = c.dateComponents([.year, .month], from: c.date(byAdding: .month, value: n, to: today)!)
                    x.day = d
                    guard let r = c.date(from: x), c.component(.day, from: r) == d, r >= today else { return nil }
                    return r
                }.first
        } else if cut("\(start)next week\(end)") != nil {
            e.day = add(.day, (9 - c.component(.weekday, from: today) - 1) % 7 + 1)
        } else if cut("\(start)next month\(end)") != nil {
            e.day = c.date(from: c.dateComponents([.year, .month], from: c.date(byAdding: .month, value: 1, to: today)!))
        } else if cut("\(start)(?:this|on the|at the) weekend\(end)") != nil {
            e.day = add(.day, (7 - c.component(.weekday, from: today)) % 7)
        } else if let g = cut("\(start)(?:(on|by|this|next|for) )(\(anyDay))(?: (morning|afternoon|evening|night))?\(end)")
            ?? cut("\(start)()(\(anyDay)) (morning|afternoon|evening|night)\(end)")
            ?? cut("\(start)()((?:sun|mon|tues|wednes|thurs|fri|satur)day)()\(end)") ?? cut("\(start)()(\(anyDay))()\(sh)")
        {
            var n = (weekday(g[2]!) - c.component(.weekday, from: today) + 7) % 7
            if n == 0 { n = 7 }
            // “Next Friday” is the one in the week that starts next Monday.
            if g[1]?.lowercased() == "next" {
                let monday = (9 - c.component(.weekday, from: today) - 1) % 7 + 1
                n = monday + (weekday(g[2]!) + 5) % 7
            }
            e.day = add(.day, n)
            if let p = g[3], !p.isEmpty { e.minute = e.minute ?? part(p) }
        }
        if let g = cut("\(start)(?:in the (morning|afternoon|evening)|at (night))\(end)") {
            e.minute = e.minute ?? part(g[1] ?? g[2]!)
        }

        // A time without a day is the next time the clock says so. Something repeating starts on a day that fits.
        if e.day == nil, e.again != nil || e.minute != nil {
            e.day = e.minute.map { $0 < Clock.minute(now) } ?? false ? add(.day, 1) : today
        }
        if let a = e.again, var d = e.day {
            while !a.fits(d) { d = c.date(byAdding: .day, value: 1, to: d)! }
            e.day = d
        }

        // How urgent, at the end or the start: “p1” or “!!”
        let edge = "(?:(?<=^)|(?<=\\s))(p[1-3]|!{1,3})(?=\\s|$)"
        for p in ["\(edge)(?=[\\s\(gap)]*$)", "^[\\s\(gap)]*\(edge)"] where e.urgent == 1 {
            guard let g = cut(p) else { continue }
            e.urgent = ["p1": 4, "p2": 3, "p3": 2, "!!!": 4, "!!": 3, "!": 2][g[1]!.lowercased()]!
        }

        // Tidy what is left.
        func swap(_ p: String, _ w: String) {
            s = s.replacingOccurrences(of: p, with: w, options: [.regularExpression, .caseInsensitive])
        }
        swap("[\\s\(gap)]*\(gap)[\\s\(gap)]*", " ")
        swap("\\s+([,.!?])", "$1")
        swap("[\\s,;–-]+$|^[\\s,;–-]+", "")
        for k in kept { if let r = s.range(of: "\u{2}") { s.replaceSubrange(r, with: k) } }
        e.title = s.trimmingCharacters(in: .whitespaces)
        return e
    }
    private static func part(_ s: String) -> Int {
        ["morning": 540, "afternoon": 900, "evening": 1140, "night": 1260][s.lowercased()] ?? 540
    }
}
