import SwiftUI

/// Today’s list, to tick off, and the same list as text to change it.
struct RoutineTab: View {
    @ObservedObject private var r = Routine.shared
    @ObservedObject private var steps = Routine.shared.steps
    @ObservedObject private var days = Routine.shared.days
    @ObservedObject private var todoist = Todoist.shared
    @State var editing = false
    @State private var text = ""
    @State private var problem: String?
    var body: some View {
        if editing {
            editor
        } else if steps.value.isEmpty {
            Empty(
                symbol: "list.bullet.rectangle", title: "Your day, one thing after the other",
                detail: "Paste or write your list with a time on each line. You’re reminded of each thing, every day.",
                button: "Write My List"
            ) { edit() }
        } else {
            TimelineView(.everyMinute) { _ in today }
        }
    }

    private var today: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Ring(value: r.list.isEmpty ? 0 : Double(r.done) / Double(r.list.count)).frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(r.done) of \(r.list.count) done").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    if let n = r.note {
                        Text(n).font(.system(size: 12)).foregroundStyle(.orange).lineLimit(1)
                    } else {
                        Text(r.next.map { ($0.start <= Clock.minute(r.now()) ? "Now, " : "Next, ") + $0.title } ?? "Nothing left today")
                            .font(.system(size: 12)).foregroundStyle(Look.dim)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                WeekBars(week: r.week)
                if todoist.on, r.unsent > 0 {
                    Pill(r.sending ? "Adding…" : "Add to Todoist") { Task { @MainActor in await r.addToTodoist() } }.disabled(r.sending)
                }
                Pill("Edit") { edit() }
            }
            .frame(height: 34).padding(.horizontal, 4)
            ScrollViewReader { p in
                Rows { ForEach(r.list) { s in line(s).id(s.id) } }
                    .onAppear { if let n = r.next { p.scrollTo(n.id, anchor: .center) } }
            }
        }
        .onAppear { todoist.refresh() }
    }

    private func line(_ s: Step) -> some View {
        let state = r.state(s)
        let m = Clock.minute(r.now())
        let current = s.id == r.next?.id
        return Row {
            Button {
                r.mark(s, state == "done" ? nil : "done")
            } label: {
                Image(systemName: state == "done" ? "checkmark.circle.fill" : state == "skipped" ? "minus.circle" : "circle")
                    .font(.system(size: 16)).foregroundStyle(state == "done" ? .green : Look.dim).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(state == "done" ? "Not done: \(s.title)" : "Done: \(s.title)")
            Text(s.time).font(.system(size: 12)).monospacedDigit().foregroundStyle(Look.dim).lineLimit(1).frame(
                width: 132, alignment: .leading)
            Text(s.title).fontWeight(current ? .semibold : .regular).lineLimit(1).foregroundStyle(state == nil ? .white : Look.dim)
            Spacer(minLength: 8)
            if let w = Medicines.shared.with(s.id) { Text(w).font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1) }
            if state == nil, s.start <= m, !current { Text("Still open").font(.system(size: 12)).foregroundStyle(.orange) }
            if state == "skipped" { Text("Skipped").font(.system(size: 12)).foregroundStyle(Look.dim) }
            if s.insist {
                Image(systemName: "bell.badge.fill").font(.system(size: 12)).foregroundStyle(Look.dim).help("Keeps reminding you")
            }
            if s.quiet { Image(systemName: "bell.slash.fill").font(.system(size: 12)).foregroundStyle(Look.dim).help("No reminder") }
            Menu {
                Button(state == "skipped" ? "Don’t Skip Today" : "Skip Today") { r.mark(s, state == "skipped" ? nil : "skipped") }
                Toggle("Remind Me", isOn: Binding(get: { !s.quiet }, set: { v in r.set(s) { $0.quiet = !v } }))
                Toggle("Keep Reminding Until Done", isOn: Binding(get: { s.insist }, set: { v in r.set(s) { $0.insist = v } }))
                Picker("Repeat", selection: Binding(get: { s.days }, set: { v in r.set(s) { $0.days = v } })) {
                    ForEach(Step.Days.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Button("Remove") { r.save(steps.value.filter { $0.id != s.id }) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.dim)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(s.title)")
        }
    }

    private func edit() {
        text = RoutineText.write(steps.value)
        problem = nil
        editing = true
    }
    private var editor: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text).font(.system(size: 13)).lineSpacing(4).scrollContentBackground(.hidden).padding(8)
                    .accessibilityLabel("Your list")
                if text.isEmpty {
                    Text("8:00 am  Water the plants\n1:00 – 1:30 pm  Lunch\n6:00 pm  Call home (weekdays)").font(.system(size: 13))
                        .lineSpacing(4)
                        .foregroundStyle(Look.dim).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.card))
            HStack(spacing: 8) {
                Text(problem ?? "Start each line with a time. Add (weekdays), (weekends) or (keep reminding) at the end if you like.")
                    .font(.system(size: 12)).foregroundStyle(problem == nil ? Look.dim : .orange).lineLimit(2)
                Spacer(minLength: 8)
                Pill("Cancel") { editing = false }
                OptionPill("Save", on: true) { save() }
            }
            .frame(height: 34)
        }
    }
    private func save() {
        let x = RoutineText.read(text)
        if let b = x.bad.first { return problem = "This line needs a time at the start: \(b.prefix(50))" }
        r.save(x.steps)
        editing = false
    }
}

/// The last seven days, today on the right.
struct WeekBars: View {
    let week: [(day: Date, part: Double?)]
    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(week, id: \.day) { w in
                Capsule().fill(Look.raised).frame(width: 6, height: 24).overlay(alignment: .bottom) {
                    if let p = w.part, p > 0 { Capsule().fill(p >= 1 ? .green : .white).frame(height: max(6, 24 * p)) }
                }
                .help(
                    w.day.formatted(.dateTime.weekday(.wide)) + ", "
                        + (w.part.map { "\(Int(($0 * 100).rounded()))% done" } ?? "nothing yet"))
            }
        }
        .accessibilityElement().accessibilityLabel("The last seven days")
        .accessibilityValue(week.compactMap(\.part).last.map { "\(Int($0 * 100))% today" } ?? "Nothing yet")
    }
}

/// The reminder that comes out of the notch. It stays until it’s answered or put away.
struct RemindCard: View {
    @ObservedObject var island: Island
    let due: [Due]
    static let most = 5
    static func long(_ d: Due) -> Bool { d.text.count > 44 }
    static func height(_ d: [Due]) -> CGFloat {
        d.count == 1 ? 118 + (long(d[0]) ? 19 : 0) : 42 + CGFloat(min(d.count, most)) * 32 + (d.count > most ? 20 : 0) + 52
    }
    private var r: Routine { .shared }
    private var minute: Int { Clock.minute(r.now()) }
    private func press(_ f: () -> Void) { if r.ready { f() } }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if due.count == 1 { one(due[0]) } else { many }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if due.contains(where: { !$0.nudge }) { Pill(due.count == 1 ? "Skip" : "Skip All") { press { r.answer(due, "skipped") } } }
                Spacer()
                Pill("In 10 Minutes") { press { r.later(due) } }
                OptionPill(
                    due.count == 1
                        ? (due[0].medicine != nil ? "Taken" : due[0].end == nil ? "Done" : "Start")
                        : due.allSatisfy { $0.medicine != nil } ? "All Taken" : "All Done", on: true
                ) { press { r.answer(due, "done") } }
            }
            .padding(.bottom, 14)
        }
        .padding(.horizontal, 16).padding(.top, island.notch.height)
        .accessibilityElement(children: .contain).accessibilityLabel("Reminder")
    }
    private func one(_ d: Due) -> some View {
        HStack(spacing: 14) {
            Image(systemName: d.symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(Look.accent).frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Look.accent.opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                Text(d.text).font(.system(size: 15, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(when(d)).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Look.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
    }
    private func when(_ d: Due) -> String {
        if let e = d.end { return "\(Clock.show(d.at)) – \(Clock.show(e))" }
        let t = minute - d.at > 5 || minute < d.at ? "Was due at \(Clock.show(d.at))" : Clock.show(d.at)
        return d.detail.map { "\(t), \($0)" } ?? t
    }
    private var many: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(minute - (due.first?.at ?? 0) > 15 ? "\(due.count) things from earlier" : "\(due.count) things now")
                .font(.system(size: 14, weight: .semibold)).frame(height: 38)
            ForEach(due.prefix(Self.most)) { d in
                HStack(spacing: 10) {
                    Button {
                        press { r.answer([d], "done") }
                    } label: {
                        Image(systemName: "circle").font(.system(size: 16)).foregroundStyle(Look.dim).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Done: \(d.text)")
                    Text(d.text).font(.system(size: 13)).lineLimit(1).layoutPriority(1)
                    if let x = d.detail { Text(x).font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1) }
                    Spacer(minLength: 8)
                    Text(Clock.show(d.at)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Look.dim)
                }
                .frame(height: 32)
            }
            if due.count > Self.most {
                Text("and \(due.count - Self.most) more").font(.system(size: 12)).foregroundStyle(Look.dim).frame(height: 20)
            }
        }
    }
}
