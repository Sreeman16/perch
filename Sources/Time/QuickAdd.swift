import SwiftUI

/// Type a sentence from anywhere and it lands in the right list, at the right time.
@MainActor
final class QuickAdd: NSObject, ObservableObject, NSWindowDelegate {
    enum Place: String, CaseIterable {
        case todoist, reminders, todo
        var label: String { ["todoist": "Todoist", "reminders": "Reminders", "todo": "\(appName) To-Do"][rawValue]! }
        var tab: Tab { self == .todo ? .todo : .reminders }
    }
    static let shared = QuickAdd()
    @Published var text = ""
    /// The date was turned down: “Tomorrow” is part of the text.
    @Published var plain = false
    @Published private(set) var note: String?
    private(set) var panel: IslandPanel?
    private var keys: Any?

    /// Where it goes: the last choice, or else the best list there is. The To-Do list needs nothing.
    var place: Place {
        get {
            let p = Prefs.d.string(forKey: "quickAddTo").flatMap(Place.init)
            if let p, ready(p) { return p }
            return ready(.todoist) ? .todoist : ready(.reminders) ? .reminders : .todo
        }
        set {
            Prefs.d.set(newValue.rawValue, forKey: "quickAddTo")
            objectWillChange.send()
        }
    }
    func ready(_ p: Place) -> Bool { p == .todoist ? Todoist.shared.on : p == .reminders ? Hub.shared.reminders.allowed : true }
    var entry: Entry { plain ? Entry(title: text.trimmingCharacters(in: .whitespaces)) : When.read(text) }
    /// A name after # that this list doesn’t have stays in the text.
    func knows(_ list: String) -> Bool {
        switch place {
        case .todoist: return Todoist.shared.projects[Routine.plain(list)] != nil
        case .reminders: return Hub.shared.reminders.hasList(list)
        case .todo: return false
        }
    }
    func choose(_ p: Place) {
        if ready(p) {
            note = nil
            place = p
        } else if p == .reminders {
            Hub.shared.reminders.ask()
            note = "Allow Reminders, then choose it again"
        } else {
            hide()
            Islands.shared.active?.open(.reminders)
            Islands.shared.active?.island.pinned = true
            Prefs.d.set("todoist", forKey: "taskSource")
        }
    }

    // MARK: adding
    func submit() {
        let e = entry
        guard !e.title.isEmpty else { return note = "Say what it’s about too" }
        hide()
        text = ""
        plain = false
        save(e)
    }
    @discardableResult func save(_ e: Entry, to p: Place? = nil) -> Task<Void, Never> {
        let p = p ?? place
        return Task { @MainActor in
            switch p {
            case .todoist:
                if let i = await Todoist.shared.add(e) {
                    // Says what Todoist made of it.
                    var got = e
                    got.day = i.due.flatMap(Medicines.date)
                    got.minute = i.at
                    return said(got, p) { Task { @MainActor in if !(await Todoist.shared.remove(i.id)) { NSSound.beep() } } }
                }
                // Nothing that was typed gets lost.
                keep(e, "\(Todoist.shared.note ?? "Todoist didn’t take it"). It’s in \(Place.todo.label).")
            case .reminders:
                if let id = Hub.shared.reminders.add(e) {
                    return said(e, p) { if !Hub.shared.reminders.remove(id) { NSSound.beep() } }
                }
                keep(e, "Reminders didn’t take it. It’s in \(Place.todo.label).")
            case .todo: keep(e, nil)
            }
        }
    }
    private func keep(_ e: Entry, _ problem: String?) {
        let t = Todo(
            text: e.list.map { "\(e.title) #\($0)" } ?? e.title, due: e.date, timed: e.day == nil ? nil : e.minute != nil, again: e.again)
        Hub.shared.todos.value.insert(t, at: 0)
        Routine.shared.update()
        said(e, .todo, problem) { Hub.shared.todos.value.removeAll { $0.id == t.id } }
    }
    private func said(_ e: Entry, _ p: Place, _ problem: String? = nil, undo: @escaping @MainActor () -> Void) {
        Islands.shared.show(
            Toast(
                symbol: problem == nil ? "checkmark" : "exclamationmark", title: e.title,
                detail: problem ?? [e.when(), p.label].compactMap { $0 }.joined(separator: ", "), color: problem == nil ? .green : .orange,
                tab: p.tab, choices: [Choice(title: "Undo", run: undo)]), for: problem == nil ? 4 : 8)
    }

    // MARK: the bar
    func toggle() { panel?.isVisible == true ? hide() : show() }
    func show(_ s: String? = nil) {
        if let s { text = s }
        plain = false
        note = nil
        let p =
            panel
            ?? {
                let p = IslandPanel(
                    contentRect: NSRect(x: 0, y: 0, width: 580, height: 112), styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: false)
                p.isOpaque = false
                p.backgroundColor = .clear
                p.hasShadow = true
                p.level = .floating
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                p.hidesOnDeactivate = false
                p.isReleasedWhenClosed = false
                p.delegate = self
                p.appearance = NSAppearance(named: .darkAqua)
                p.contentView = FirstMouseHosting(rootView: QuickAddView(q: self))
                return p
            }()
        panel = p
        let s = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        p.setFrameOrigin(NSPoint(x: s.midX - 290, y: s.minY + s.height * 0.78 - 112))
        p.makeKeyAndOrderFront(nil)
        if keys == nil {
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                let code = e.keyCode
                return MainActor.assumeIsolated { self?.key(code) == true } ? nil : e
            }
        }
        Task { @MainActor in await Todoist.shared.learnProjects() }
    }
    /// What was typed is still there the next time.
    func hide() {
        if let k = keys {
            NSEvent.removeMonitor(k)
            keys = nil
        }
        panel?.orderOut(nil)
    }
    func windowDidResignKey(_ n: Notification) { hide() }
    func key(_ code: UInt16) -> Bool {
        guard panel?.isVisible == true else { return false }
        switch code {
        case 53: hide()
        case 36, 76: submit()
        case 48:
            let all = Place.allCases.filter(ready)
            place = all[((all.firstIndex(of: place) ?? 0) + 1) % all.count]
        default: return false
        }
        return true
    }
}

struct QuickAddView: View {
    @ObservedObject var q: QuickAdd
    @ObservedObject private var todoist = Todoist.shared
    @ObservedObject private var reminders = Hub.shared.reminders
    @FocusState private var focused: Bool
    var body: some View {
        let e = q.entry
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(Look.dim)
                TextField("", text: $q.text, prompt: Text("Call the bank tomorrow 4pm").foregroundStyle(Look.dim)).textFieldStyle(.plain)
                    .font(.system(size: 19)).focused($focused).accessibilityLabel("What to add")
                    .onChange(of: q.text) { if q.text.isEmpty { q.plain = false } }
            }
            .padding(.horizontal, 20).frame(height: 60)
            HStack(spacing: 8) {
                if let n = q.note {
                    Text(n).font(.system(size: 12.5)).foregroundStyle(.orange).lineLimit(1)
                } else if let w = e.when() {
                    Text(detail(w, e)).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Button {
                        q.plain = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Look.dim).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Keep it as text, without a date").accessibilityLabel("No date")
                } else {
                    Text(q.text.isEmpty ? "Dates, times and “every Monday” are understood" : detail("No date", e)).font(.system(size: 12.5))
                        .foregroundStyle(Look.dim).lineLimit(1)
                }
                Spacer(minLength: 8)
                ForEach(QuickAdd.Place.allCases, id: \.self) { p in
                    Button {
                        q.choose(p)
                    } label: {
                        Text(p.label).font(.system(size: 12, weight: .semibold)).fixedSize()
                            .foregroundStyle(q.place == p ? .black : q.ready(p) ? .white : Look.dim).padding(.horizontal, 11).frame(
                                height: 28
                            )
                            .background(Capsule().fill(q.place == p ? .white : Look.raised)).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).help(q.ready(p) ? "Tab changes the list" : "Connect \(p.label)")
                    .accessibilityAddTraits(q.place == p ? .isSelected : [])
                }
            }
            .padding(.leading, 20).padding(.trailing, 14).frame(height: 40).padding(.bottom, 12)
        }
        .foregroundStyle(.white)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Look.card))
        .frame(width: 580, height: 112)
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in focused = true }
    }
    private func detail(_ w: String, _ e: Entry) -> String {
        var s = [w]
        if e.urgent > 1 { s.append(["", "", "low priority", "medium priority", "high priority"][e.urgent]) }
        if let l = e.list, q.knows(l) { s.append("in \(l)") }
        return s.joined(separator: ", ")
    }
}

/// The same sentence, typed at the top of one of the lists.
struct TaskField: View {
    let place: QuickAdd.Place
    @State private var text = ""
    var body: some View {
        HStack(spacing: 8) {
            Field(prompt: "Add something, such as “Call the bank tomorrow 4pm”", text: $text) {
                let e = When.read(text)
                guard !e.title.isEmpty else { return }
                QuickAdd.shared.save(e, to: place)
                text = ""
            }
            if let w = When.read(text).when() { Text(w).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize() }
        }
    }
}
