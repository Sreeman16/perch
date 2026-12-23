import SwiftUI

/// What to take today, how much is left, and what was taken before.
struct MedicineTab: View {
    @ObservedObject private var m = Medicines.shared
    @ObservedObject private var list = Medicines.shared.list
    @ObservedObject private var doses = Medicines.shared.doses
    @ObservedObject private var routine = Routine.shared.steps
    @State var history = false
    @State var span = 30
    @State private var deleting: Medicine?
    var body: some View {
        if let d = m.draft {
            // The form can ask once more after the draft is gone.
            MedicineForm(m: Binding(get: { m.draft ?? d }, set: { if m.draft != nil { m.draft = $0 } })).id(d.id)
        } else if history {
            past
        } else if list.value.isEmpty {
            Empty(
                symbol: "pills.fill", title: "Never wonder if you took it",
                detail: "Perch reminds you until you answer, counts what’s left and keeps a history. It all stays on this Mac.",
                button: "Add a Medicine"
            ) { m.draft = m.new() }
        } else {
            TimelineView(.everyMinute) { _ in today }
        }
    }

    // MARK: today
    private var today: some View {
        let lines = m.lines
        let taken = lines.filter { $0.dose?.state == .taken }.count
        let idle = m.active.filter { x in !lines.contains { $0.medicine.id == x.id } }
        let old = list.value.filter { !m.current($0) }
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Ring(value: lines.isEmpty ? 0 : Double(taken) / Double(lines.count)).frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(lines.isEmpty ? "Nothing planned today" : "\(taken) of \(lines.count) taken").font(
                        .system(size: 13, weight: .semibold)
                    ).monospacedDigit()
                    if let n = lines.first(where: { $0.dose == nil }) {
                        Text("Next, \(n.medicine.name) at \(Clock.show(n.slot.at))").font(.system(size: 12)).foregroundStyle(Look.dim)
                            .lineLimit(1)
                    } else if !lines.isEmpty {
                        Text("Nothing left today").font(.system(size: 12)).foregroundStyle(Look.dim)
                    }
                }
                Spacer(minLength: 8)
                Pill("History") { history = true }
                Pill("Add") { m.draft = m.new() }
            }
            .frame(height: 34).padding(.horizontal, 4)
            Rows {
                ForEach(lines) { line($0) }
                ForEach(idle) { needed($0) }
                ForEach(old) { stopped($0) }
            }
        }
        .confirmationDialog(
            "Delete \(deleting?.name ?? "") and its history?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete", role: .destructive) { if let d = deleting { m.delete(d) } }
        } message: {
            Text("This can’t be undone.")
        }
    }
    private func name(_ x: Medicine, _ faded: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(x.name).foregroundStyle(faded ? Look.dim : .white).lineLimit(1).layoutPriority(1)
            Text(x.about).font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1)
        }
    }
    @ViewBuilder private func rest(_ x: Medicine) -> some View {
        if let r = m.rest(x) {
            Text(r).font(.system(size: 12)).monospacedDigit().foregroundStyle(m.low(x) ? .orange : Look.dim).lineLimit(1).fixedSize()
        }
    }
    private func line(_ l: Medicines.Line) -> some View {
        let state = l.dose?.state
        let x = l.medicine
        let late = state == nil && Clock.minute(m.now()) - l.slot.at > 10
        return Row {
            Button {
                m.record(x, l.slot, state == .taken ? nil : .taken)
            } label: {
                Image(systemName: state == .taken ? "checkmark.circle.fill" : state == .skipped ? "minus.circle" : "circle")
                    .font(.system(size: 16)).foregroundStyle(state == .taken ? .green : Look.dim).frame(width: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(state == .taken ? "Not taken: \(x.name)" : "Taken: \(x.name)")
            Text(Clock.show(l.slot.at)).font(.system(size: 12)).monospacedDigit().foregroundStyle(late ? .orange : Look.dim).lineLimit(1)
                .frame(width: 74, alignment: .leading)
            name(x, state != nil)
            Spacer(minLength: 8)
            if state == .taken, let d = l.dose {
                Text("Taken \(d.at.formatted(date: .omitted, time: .shortened))").font(.system(size: 12)).monospacedDigit().foregroundStyle(
                    Look.dim
                ).fixedSize()
            } else if state == .skipped {
                Text("Skipped").font(.system(size: 12)).foregroundStyle(Look.dim)
            }
            rest(x)
            more(x) {
                Button(state == .skipped ? "Don’t Skip" : "Skip This One") { m.record(x, l.slot, state == .skipped ? nil : .skipped) }
            }
        }
    }
    private func needed(_ x: Medicine) -> some View {
        let planned = m.scheduled(x)
        let wait = m.wait(x)
        return Row {
            Image(systemName: "pills.fill").font(.system(size: 12)).foregroundStyle(Look.dim).frame(width: 20)
            Text(planned ? m.next(x).map { $0.formatted(.dateTime.weekday(.wide)) } ?? "Later" : "As needed").font(.system(size: 12))
                .foregroundStyle(Look.dim).lineLimit(1).frame(width: 74, alignment: .leading)
            name(x)
            Spacer(minLength: 8)
            if let w = wait {
                Text(
                    "Wait until \(w.formatted(date: Calendar.current.isDate(w, inSameDayAs: m.now()) ? .omitted : .abbreviated, time: .shortened))"
                )
                .font(.system(size: 12)).foregroundStyle(.orange).fixedSize()
            } else if let d = m.latest(x), !planned {
                Text("Last \(ago(d.at))").font(.system(size: 12)).foregroundStyle(Look.dim).fixedSize()
            }
            rest(x)
            if !planned { Pill("Take") { m.take(x) } }
            more(x) { EmptyView() }
        }
    }
    private func ago(_ d: Date) -> String {
        let t = d.formatted(date: .omitted, time: .shortened)
        let n = Calendar.current.dateComponents(
            [.day], from: Calendar.current.startOfDay(for: d), to: Calendar.current.startOfDay(for: m.now())
        ).day!
        return n == 0 ? "at \(t)" : n == 1 ? "yesterday, \(t)" : d.formatted(.dateTime.day().month())
    }
    private func stopped(_ x: Medicine) -> some View {
        Row {
            Image(systemName: "pause.circle").font(.system(size: 14)).foregroundStyle(Look.dim).frame(width: 20)
            Text("Stopped").font(.system(size: 12)).foregroundStyle(Look.dim).frame(width: 74, alignment: .leading)
            name(x, true)
            Spacer(minLength: 8)
            Menu {
                Button("Take It Again") { m.resume(x) }
                Button("Delete with History…") { deleting = x }
            } label: {
                dots
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(x.name)")
        }
    }
    private var dots: some View { Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.dim) }
    private func more<C: View>(_ x: Medicine, @ViewBuilder _ first: () -> C) -> some View {
        Menu {
            first()
            Button("Edit…") { m.draft = x }
            Menu("I Got More") {
                ForEach([10.0, 20, 28, 30, 60, 90, 100], id: \.self) { n in Button("Add \(Int(n))") { m.add(n, to: x) } }
            }
            Button("Stop Taking It") { m.stop(x) }
            Button("Delete with History…") { deleting = x }
        } label: {
            dots
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(x.name)")
    }

    // MARK: before
    private var past: some View {
        let all = m.past(span)
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Round("chevron.left", "Back to today") { history = false }
                ForEach([7, 30, 90], id: \.self) { n in OptionPill("\(n) days", on: span == n) { span = n } }
                Spacer(minLength: 8)
                Pill("Save as PDF…") { MedicineReport.save(all, span) }
            }
            .frame(height: 34)
            if all.isEmpty {
                Empty(symbol: "pills.fill", title: "Nothing recorded yet")
            } else {
                Rows {
                    ForEach(all) { p in
                        Row(height: 50) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.medicine.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(p.summary).font(.system(size: 12)).monospacedDigit().foregroundStyle(Look.dim).lineLimit(1)
                            }
                            Spacer(minLength: 12)
                            DoseBars(past: p, span: span, now: m.now())
                        }
                    }
                    ForEach(all.flatMap(\.doses).sorted { $0.at > $1.at }) { d in entry(d) }
                }
            }
        }
        .onAppear { m.settle() }
    }
    private func entry(_ d: Dose) -> some View {
        let x = list.value.first { $0.id == d.medicine }
        return Row(height: 32) {
            Text(Medicines.date(d.day)?.formatted(.dateTime.weekday().day().month()) ?? d.day).font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(Look.dim).frame(width: 96, alignment: .leading)
            Text(d.due.map(Clock.show) ?? "As needed").font(.system(size: 12)).monospacedDigit().foregroundStyle(Look.dim).frame(
                width: 74, alignment: .leading)
            Text(x?.name ?? "").lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                Button("Taken") { m.correct(d, .taken) }
                if d.slot != nil {
                    Button("Skipped") { m.correct(d, .skipped) }
                    Button("No Record") { m.correct(d, .missed) }
                } else {
                    Button("Remove") { m.correct(d, nil) }
                }
            } label: {
                Text(MedicineReport.state(d)).font(.system(size: 12)).foregroundStyle(d.state == .missed ? .orange : .white)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Click to correct it")
        }
    }
}

/// A bar for each day, the newest on the right.
struct DoseBars: View {
    let past: Medicines.Past, span: Int, now: Date
    var body: some View {
        let wide: CGFloat = span > 30 ? 2 : span > 7 ? 5 : 10
        HStack(alignment: .bottom, spacing: span > 30 ? 1.5 : 3) {
            ForEach((0..<span).reversed(), id: \.self) { n in
                let k = Usage.key(Calendar.current.date(byAdding: .day, value: -n, to: now)!)
                let p = past.part(k)
                Capsule().fill(p == nil ? Look.raised : p! >= 1 ? .green : p! > 0 ? .orange : Color(red: 0.75, green: 0.3, blue: 0.26))
                    .frame(width: wide, height: p == nil ? 6 : 24)
            }
        }
        .frame(height: 24, alignment: .bottom).accessibilityElement().accessibilityLabel("The last \(span) days")
        .accessibilityValue(past.summary)
    }
}

/// Everything about one medicine.
struct MedicineForm: View {
    @Binding var m: Medicine
    @ObservedObject private var all = Medicines.shared
    @ObservedObject private var routine = Routine.shared.steps
    @State private var problem: String?
    @State private var kind = 0
    @State private var left = ""
    @State private var loaded = false
    private var isNew: Bool { !all.list.value.contains { $0.id == m.id } }
    var body: some View {
        VStack(spacing: 8) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Field(prompt: "Name", text: $m.name).frame(width: 230)
                        Field(prompt: "Strength or note, such as 500 mg with food", text: $m.detail)
                    }
                    HStack(spacing: 8) {
                        OptionPill("At set times", on: kind == 0) { kind = 0 }
                        if !routine.value.isEmpty || !m.lines.isEmpty { OptionPill("With my routine", on: kind == 1) { kind = 1 } }
                        OptionPill("When needed", on: kind == 2) { kind = 2 }
                    }
                    .frame(height: 34)
                    when
                    HStack(spacing: 8) {
                        box("Take") {
                            Text(m.each.formatted()).monospacedDigit().fontWeight(.semibold)
                            Stepper("", value: $m.each, in: 0.5...50, step: 0.5).labelsHidden()
                            Picker("", selection: $m.unit) {
                                ForEach(Medicine.Unit.allCases, id: \.self) { Text(m.each > 1 ? $0.many : $0.rawValue).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                        }
                        box("I have") {
                            TextField("", text: $left, prompt: Text("Not counted").foregroundStyle(Look.dim)).textFieldStyle(.plain).frame(
                                width: 78
                            )
                            .accessibilityLabel("How many you have")
                        }
                        box("Until") {
                            if m.last == nil {
                                Button("No end") { m.last = Usage.key(Calendar.current.date(byAdding: .day, value: 6, to: all.now())!) }
                                    .buttonStyle(
                                        .plain
                                    ).foregroundStyle(Look.dim).help("Click to choose the last day")
                            } else {
                                DatePicker(
                                    "",
                                    selection: Binding(
                                        get: { m.last.flatMap(Medicines.date) ?? all.now() }, set: { m.last = Usage.key($0) }),
                                    displayedComponents: .date
                                ).labelsHidden().fixedSize()
                                clear("No end") { m.last = nil }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            HStack(spacing: 8) {
                Text(problem ?? "Perch only reminds and counts. Follow what your doctor or pharmacist says.").font(.system(size: 12))
                    .foregroundStyle(problem == nil ? Look.dim : .orange).lineLimit(2)
                Spacer(minLength: 8)
                Pill("Cancel") { all.draft = nil }
                OptionPill(isNew ? "Add" : "Save", on: true) { save() }
            }
            .frame(height: 34)
        }
        .font(.system(size: 13))
        .onAppear {
            guard !loaded else { return }
            loaded = true
            kind = !m.lines.isEmpty ? 1 : m.times.isEmpty ? 2 : 0
            left = m.left.map { $0.formatted(.number.grouping(.never)) } ?? ""
        }
    }
    private func box<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(t).foregroundStyle(Look.dim)
            c()
        }
        .padding(.horizontal, 12).frame(height: 34).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.card))
    }
    private func clear(_ l: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Look.dim).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(l).help(l)
    }
    @ViewBuilder private var when: some View {
        switch kind {
        case 0:
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(m.times.indices, id: \.self) { i in
                            HStack(spacing: 6) {
                                DatePicker("", selection: time(i), displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                                if m.times.count > 1 { clear("Remove this time") { m.times.remove(at: i) } }
                            }
                            .padding(.horizontal, 8).frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.card))
                        }
                        Pill("Add Time") { m.times.append(min(1439, (m.times.last ?? 240) + 240)) }
                    }
                }
                HStack(spacing: 3) {
                    ForEach(week, id: \.self) { d in
                        let on = m.days.isEmpty || m.days.contains(d)
                        Button {
                            var s = m.days.isEmpty ? Set(1...7) : m.days
                            if on { s.remove(d) } else { s.insert(d) }
                            m.days = s.count == 7 ? [] : s.isEmpty ? [d] : s
                        } label: {
                            Text(Calendar.current.veryShortWeekdaySymbols[d - 1]).font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(on ? .black : Look.dim).frame(width: 24, height: 24)
                                .background(Circle().fill(on ? .white : Look.card)).contentShape(Circle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(Calendar.current.weekdaySymbols[d - 1]).accessibilityAddTraits(
                            on ? .isSelected : [])
                    }
                }
            }
            .frame(height: 34)
        case 1:
            Menu {
                ForEach(routine.value) { s in
                    Toggle(
                        "\(Clock.show(s.start))  \(s.title.prefix(60))",
                        isOn: Binding(
                            get: { m.lines.contains(s.id) }, set: { if $0 { m.lines.insert(s.id) } else { m.lines.remove(s.id) } }))
                }
            } label: {
                let n = routine.value.filter { m.lines.contains($0.id) }
                Text(n.isEmpty ? "Choose when" : n.map { "\(Clock.show($0.start)) \($0.title)" }.joined(separator: ", ")).lineLimit(1)
            }
            .menuStyle(.borderlessButton).padding(.horizontal, 12).frame(maxWidth: 420).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.card))
        default:
            box("At least") {
                Text(m.apart.map { "\($0) \($0 == 1 ? "hour" : "hours")" } ?? "any time").fontWeight(.semibold).monospacedDigit()
                Text("apart").foregroundStyle(Look.dim)
                Stepper("", value: Binding(get: { m.apart ?? 0 }, set: { m.apart = $0 == 0 ? nil : $0 }), in: 0...72).labelsHidden()
            }
        }
    }
    /// The week as it starts here.
    private var week: [Int] { (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 } }
    private func time(_ i: Int) -> Binding<Date> {
        Binding(
            get: {
                let t = m.times.indices.contains(i) ? m.times[i] : 0
                return Calendar.current.date(bySettingHour: t / 60, minute: t % 60, second: 0, of: Date()) ?? Date()
            }, set: { if m.times.indices.contains(i) { m.times[i] = Clock.minute($0) } })
    }
    /// Reads “12,5” as well as “12.5”.
    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return Double(t).flatMap { $0.isFinite && $0 >= 0 && $0 < 100_000 ? $0 : nil }
    }
    private func save() {
        var x = m
        x.name = x.name.trimmingCharacters(in: .whitespaces)
        x.detail = x.detail.trimmingCharacters(in: .whitespaces)
        if x.name.isEmpty { return problem = "It needs a name" }
        if left.trimmingCharacters(in: .whitespaces).isEmpty {
            x.left = nil
        } else {
            guard let n = Self.number(left) else { return problem = "“I have” needs a number, or nothing" }
            x.left = n
        }
        if kind == 1, x.lines.isEmpty { return problem = "Choose at least one line of your routine" }
        if kind == 0, x.times.isEmpty { x.times = [480] }
        if kind != 0 { x.times = [] }
        if kind != 1 { x.lines = [] }
        if kind != 2 { x.apart = nil }
        all.save(x)
        all.draft = nil
    }
}

/// The history on paper, to take along to a doctor.
@MainActor
enum MedicineReport {
    static let size = CGSize(width: 595, height: 842)
    static func state(_ d: Dose) -> String {
        switch d.state {
        case .taken:
            return d.due == nil || abs(Clock.minute(d.at) - d.due!) > 30 || Usage.key(d.at) != d.day
                ? "Taken at \(d.at.formatted(date: Usage.key(d.at) == d.day ? .omitted : .abbreviated, time: .shortened))" : "Taken"
        case .skipped: return "Skipped"
        case .missed: return "No record"
        }
    }
    static func save(_ p: [Medicines.Past], _ span: Int) {
        let s = NSSavePanel()
        s.nameFieldStringValue = "Medicine History.pdf"
        s.allowedContentTypes = [.pdf]
        NSApp.activate(ignoringOtherApps: true)
        guard s.runModal() == .OK, let u = s.url else { return }
        if write(p, span, to: u) {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else {
            showAlert("The PDF couldn’t be saved", "Try another folder.")
        }
    }
    struct Entry: Identifiable { let id: UUID, day: String, due: String, name: String, state: String, missed: Bool }
    static func write(_ p: [Medicines.Past], _ span: Int, to u: URL, now: Date = Date()) -> Bool {
        let names = Dictionary(p.map { ($0.id, $0.medicine.name) }, uniquingKeysWith: { a, _ in a })
        let rows = p.flatMap(\.doses).sorted { ($0.day, $0.due ?? Clock.minute($0.at)) > ($1.day, $1.due ?? Clock.minute($1.at)) }.map {
            d in
            Entry(
                id: d.id, day: Medicines.date(d.day)?.formatted(.dateTime.weekday().day().month().year()) ?? d.day,
                due: d.due.map(Clock.show) ?? "When needed", name: names[d.medicine] ?? "", state: state(d), missed: d.state == .missed)
        }
        // The summary first, then the days, as many as fit on a page.
        var pages: [(p: [Medicines.Past], r: [Entry])] = []
        var heads = p[...]
        var rest = rows[...]
        repeat {
            let h = heads.prefix(pages.isEmpty ? 12 : 13)
            heads = heads.dropFirst(h.count)
            let room = heads.isEmpty ? Int((size.height - 112 - (pages.isEmpty ? 72 : 0) - CGFloat(h.count) * 50 - 34) / 19) : 0
            let r = rest.prefix(max(0, room))
            rest = rest.dropFirst(r.count)
            pages.append((Array(h), Array(r)))
        } while !heads.isEmpty || !rest.isEmpty
        var box = CGRect(origin: .zero, size: size)
        guard let c = CGContext(u as CFURL, mediaBox: &box, nil) else { return false }
        let from = Calendar.current.date(byAdding: .day, value: 1 - span, to: now)!
        let title = "\(from.formatted(.dateTime.day().month(.wide).year())) to \(now.formatted(.dateTime.day().month(.wide).year()))"
        for (i, x) in pages.enumerated() {
            c.beginPDFPage(nil)
            let v = ReportPage(first: i == 0, title: title, past: x.p, rows: x.r, foot: "Page \(i + 1) of \(pages.count)")
            ImageRenderer(content: v).render { _, draw in draw(c) }
            c.endPDFPage()
        }
        c.closePDF()
        return FileManager.default.fileExists(atPath: u.path)
    }
}

struct ReportPage: View {
    let first: Bool, title: String, past: [Medicines.Past], rows: [MedicineReport.Entry], foot: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if first {
                Text("Medicine history").font(.system(size: 22, weight: .semibold)).frame(height: 32, alignment: .bottom)
                Text(title).font(.system(size: 11)).foregroundStyle(Color(white: 0.4)).frame(height: 40, alignment: .top)
            }
            ForEach(past) { p in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.medicine.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text("\(p.medicine.about), \(Medicines.shared.plan(p.medicine))").font(.system(size: 10)).foregroundStyle(
                            Color(white: 0.4)
                        )
                        .lineLimit(2)
                    }
                    Spacer(minLength: 20)
                    Text(p.summary).font(.system(size: 11)).monospacedDigit()
                }
                .frame(height: 50, alignment: .topLeading)
            }
            if !rows.isEmpty {
                Spacer().frame(height: 14)
                ForEach(rows) { r in
                    HStack(spacing: 0) {
                        Text(r.day).frame(width: 120, alignment: .leading)
                        Text(r.due).frame(width: 80, alignment: .leading)
                        Text(r.name).lineLimit(1).frame(width: 170, alignment: .leading)
                        Text(r.state).fontWeight(r.missed ? .semibold : .regular)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 10)).monospacedDigit().frame(height: 19)
                }
            }
            Spacer(minLength: 0)
            Text(foot).font(.system(size: 9)).foregroundStyle(Color(white: 0.4))
        }
        .foregroundStyle(.black).padding(48).frame(width: MedicineReport.size.width, height: MedicineReport.size.height).background(.white)
        .environment(\.colorScheme, .light)
    }
}
