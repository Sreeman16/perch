import SwiftUI

struct Command: Identifiable {
    let id: String, title: String, symbol: String
    var icon: URL?
    var hint = ""
    let run: @MainActor () -> Void
}

/// Finds commands, apps and copied text.
@MainActor
final class CommandFinder: ObservableObject {
    @Published var query = "" { didSet { search() } }
    @Published private(set) var results: [Command] = []
    @Published var picked = 0
    private var apps: [Command] = []

    func reset() {
        query = ""
        picked = 0
        loadApps()
        search()
    }

    private func loadApps() {
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [String: URL] = [:]
            for dir in [
                "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                NSHomeDirectory() + "/Applications",
            ] {
                for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                    found[String(f.dropLast(4))] = found[String(f.dropLast(4))] ?? URL(fileURLWithPath: dir + "/" + f)
                }
            }
            found["Finder"] = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.apps = found.map { n, u in
                        Command(id: u.path, title: n, symbol: "app", icon: u, hint: "App") {
                            NSWorkspace.shared.openApplication(at: u, configuration: .init())
                        }
                    }
                    self.search()
                }
            }
        }
    }

    private var commands: [Command] {
        let h = Hub.shared
        var c = [
            Command(id: "awake", title: h.awake.on ? "Let the Mac Sleep" : "Keep the Mac Awake", symbol: "cup.and.saucer.fill") {
                h.awake.toggle()
                Islands.shared.show(Toast(symbol: "cup.and.saucer.fill", title: h.awake.on ? "Staying awake" : "Sleeping as usual"))
            },
            Command(id: "mic", title: h.sound.micMuted ? "Turn Microphone On" : "Mute Microphone", symbol: "mic.slash.fill") {
                if h.sound.toggleMic() {
                    Islands.shared.show(
                        Toast(
                            symbol: h.sound.micMuted ? "mic.slash.fill" : "mic.fill",
                            title: h.sound.micMuted ? "Microphone muted" : "Microphone on"))
                } else {
                    NSSound.beep()
                }
            },
            Command(id: "play", title: h.media.playing ? "Pause Music" : "Play Music", symbol: "playpause.fill") { h.media.send(.toggle) },
            Command(id: "next", title: "Next Song", symbol: "forward.fill") { h.media.send(.next) },
            Command(id: "add", title: "Quick Add a Task", symbol: "plus") { QuickAdd.shared.show() },
            Command(id: "settings", title: "\(appName) Settings", symbol: "gearshape.fill") { SettingsWindow.show() },
        ]
        if h.timer.active {
            c.insert(
                Command(id: "stop", title: "Stop Timer", symbol: "stop.fill") {
                    h.pomodoro.stop()
                    h.timer.stop()
                }, at: 0)
        }
        let cap = Capture.shared
        c += [
            Command(id: "shot", title: "Take Screenshot", symbol: "camera.viewfinder") { cap.screenshot() },
            Command(id: "shotall", title: "Screenshot Whole Screen", symbol: "macwindow") { cap.screenshot(whole: true) },
            Command(id: "rec", title: cap.recording == nil ? "Record Screen" : "Stop Recording", symbol: "record.circle") { cap.record() },
            Command(id: "ocr", title: "Copy Text from Screen", symbol: "text.viewfinder") { cap.text() },
            Command(id: "qr", title: "Scan QR Code on Screen", symbol: "qrcode.viewfinder") { cap.code() },
            Command(id: "long", title: "Long Screenshot", symbol: "arrow.up.and.down.text.horizontal") { LongShot.shared.start() },
            Command(id: "color", title: "Pick Color", symbol: "eyedropper") { cap.color() },
            Command(id: "pomo", title: "Start Pomodoro", symbol: "timer") { h.pomodoro.start(h.timer) },
            Command(id: "dark", title: "Toggle Dark Mode", symbol: "circle.lefthalf.filled") { Switches.dark.toggle() },
            Command(id: "keys", title: "Lock Keyboard for Cleaning", symbol: "keyboard") { Keys.shared.clean() },
            Command(id: "display", title: "Turn Display Off", symbol: "display") { Switches.displayOff() },
            Command(id: "lens", title: Magnifier.shared.on ? "Close Magnifier" : "Magnifier", symbol: "plus.magnifyingglass") {
                Magnifier.shared.toggle()
            },
            Command(id: "words", title: "Rewrite or Look Up Selected Text", symbol: "text.cursor") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { TextActions.shared.open() }
            },
            Command(
                id: "bright", title: Tone.shared.boost > 0 ? "Turn Off Extra Brightness" : "Extra Brightness",
                symbol: "sun.max.trianglebadge.exclamationmark"
            ) { Tone.shared.setBoost(Tone.shared.boost > 0 ? 0 : 1) },
            Command(id: "shelf", title: "Show Files Beside the Pointer", symbol: "tray.full.fill") {
                Shelf.shared.show(at: NSEvent.mouseLocation)
            },
            Command(id: "song", title: "Name the Song Playing Around You", symbol: "waveform") { SongFinder.shared.find() },
            Command(
                id: "lid", title: Lid.shared.on ? "Let the Mac Sleep When Closed" : "Stay Awake with the Lid Closed",
                symbol: "laptopcomputer"
            ) { Lid.shared.toggle() },
            Command(id: "lock", title: "Lock Mac", symbol: "lock.fill") { Switches.lock() },
        ]
        c += Snap.allCases.map { z in
            Command(id: "snap-" + z.rawValue, title: "Move Window: \(z.label)", symbol: "rectangle.split.2x1") {
                WindowMover.shared.snap(z)
            }
        }
        c += h.snippets.value.map { x in
            Command(id: "snip-" + x.id.uuidString, title: x.trigger + "  " + x.text, symbol: "text.badge.plus", hint: "Copy") {
                let b = NSPasteboard.general
                b.clearContents()
                b.setString(x.text, forType: .string)
            }
        }
        c += Tab.allCases.map { t in
            Command(id: "tab-" + t.rawValue, title: "Open \(t.label)", symbol: t.symbol) {
                Islands.shared.active?.open(t)
                Islands.shared.active?.island.pinned = true
            }
        }
        return c
    }

    /// "timer 12", "12 min" or "1h 30m".
    nonisolated static func minutes(in q: String) -> Int? {
        let s = q.lowercased()
        func n(_ p: String) -> Int? { s.range(of: p, options: .regularExpression).flatMap { Int(s[$0].filter(\.isNumber)) } }
        let h = n("\\b[0-9]{1,2} ?h(ours?|r)?\\b")
        let m = n("\\b[0-9]{1,3} ?m(in(ute)?s?)?\\b")
        if h != nil || m != nil {
            let t = (h ?? 0) * 60 + (m ?? 0)
            return (1...1440).contains(t) ? t : nil
        }
        return s.hasPrefix("timer") ? n("\\b[0-9]{1,3}\\b").flatMap { (1...1440).contains($0) ? $0 : nil } : nil
    }

    /// Higher is better; nil means no match. Starts of names and words come first, then letters in order.
    nonisolated static func score(_ q: String, _ title: String) -> Int? {
        let a = q.lowercased().trimmingCharacters(in: .whitespaces)
        let t = title.lowercased()
        if a.isEmpty { return 0 }
        if t.hasPrefix(a) { return 1000 - t.count }
        if t.contains(" " + a) { return 800 - t.count }
        if t.contains(a) { return 600 - t.count }
        var i = t.startIndex
        var gaps = 0
        for ch in a {
            guard let f = t[i...].firstIndex(of: ch) else { return nil }
            gaps += t.distance(from: i, to: f)
            i = t.index(after: f)
        }
        return 300 - gaps * 10 - t.count
    }

    private func search() {
        picked = 0
        let q = query
        var pool = commands
        if q.trimmingCharacters(in: .whitespaces).isEmpty {
            results = Array(pool.prefix(7))
            return
        }
        pool += apps
        var r = pool.compactMap { c in Self.score(q, c.title).map { ($0, c) } }.sorted {
            $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.title < $1.1.title
        }.prefix(7).map(\.1)
        if q.count > 1 {
            let l = q.lowercased()
            r += Hub.shared.clips.items.filter { $0.title.lowercased().contains(l) }.prefix(3).map { c in
                Command(id: c.id.uuidString, title: c.title, symbol: c.symbol, hint: "Copy") { Hub.shared.clips.copy(c) }
            }
        }
        if let m = Self.minutes(in: q) {
            r.insert(
                Command(id: "timer", title: "Start a \(m)-minute timer", symbol: "timer") { Hub.shared.timer.start(Double(m) * 60) }, at: 0)
        }
        if Calc.looksLikeSum(q), let v = Calc.value(q) {
            let t = Calc.text(v)
            r.insert(
                Command(id: "calc", title: t, symbol: "equal", hint: "Copy") {
                    let b = NSPasteboard.general
                    b.clearContents()
                    b.setString(t, forType: .string)
                }, at: 0)
        }
        let e = When.read(q)
        if e.day != nil, !e.title.isEmpty, q.contains(" ") {
            let c = Command(id: "task", title: "Add “\(e.title)”, \(e.when() ?? "")", symbol: "plus", hint: QuickAdd.shared.place.label) {
                QuickAdd.shared.save(e)
            }
            r.insert(c, at: min(r.count, r.first.map { ["timer", "calc"].contains($0.id) } ?? false ? 1 : 0))
        }
        if let u = WebTab.url(0, q) {
            r = Array(r.prefix(8))
            r.append(Command(id: "web", title: "Search the web for “\(q)”", symbol: "globe") { NSWorkspace.shared.open(u) })
        }
        results = Array(r.prefix(9))
    }
}

@MainActor
final class Palette: NSObject, NSWindowDelegate {
    static let shared = Palette()
    let finder = CommandFinder()
    private(set) var panel: IslandPanel?
    private var keys: Any?

    func toggle() { panel?.isVisible == true ? hide() : show() }
    func show() {
        let p =
            panel
            ?? {
                let p = IslandPanel(
                    contentRect: NSRect(x: 0, y: 0, width: 580, height: 420), styleMask: [.borderless, .nonactivatingPanel],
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
                p.contentView = FirstMouseHosting(rootView: PaletteView(finder: finder, done: { [weak self] in self?.run($0) }))
                return p
            }()
        panel = p
        finder.reset()
        let s = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        p.setFrameOrigin(NSPoint(x: s.midX - 290, y: s.minY + s.height * 0.78 - 420))
        p.makeKeyAndOrderFront(nil)
        if keys == nil {
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                let code = e.keyCode
                return MainActor.assumeIsolated { self?.key(code) == true } ? nil : e
            }
        }
    }
    func hide() {
        if let k = keys {
            NSEvent.removeMonitor(k)
            keys = nil
        }
        panel?.orderOut(nil)
    }
    func windowDidResignKey(_ n: Notification) { hide() }

    func key(_ code: UInt16) -> Bool {
        let n = finder.results.count
        switch code {
        case 53: hide()
        case 125: if n > 0 { finder.picked = (finder.picked + 1) % n }
        case 126: if n > 0 { finder.picked = (finder.picked + n - 1) % n }
        case 36, 76: if finder.results.indices.contains(finder.picked) { run(finder.results[finder.picked]) }
        default: return false
        }
        return true
    }
    private func run(_ c: Command) {
        hide()
        c.run()
    }
}

struct PaletteView: View {
    @ObservedObject var finder: CommandFinder
    let done: (Command) -> Void
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(Look.dim)
                TextField("", text: $finder.query, prompt: Text("Search apps and commands").foregroundStyle(Look.dim)).textFieldStyle(
                    .plain
                ).font(.system(size: 19)).focused($focused)
            }
            .padding(.horizontal, 20).frame(height: 60)
            VStack(spacing: 2) {
                ForEach(Array(finder.results.enumerated()), id: \.element.id) { i, c in
                    Button {
                        done(c)
                    } label: {
                        HStack(spacing: 12) {
                            if let u = c.icon {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 24, height: 24)
                            } else {
                                Image(systemName: c.symbol).font(.system(size: 14, weight: .medium)).frame(width: 24)
                            }
                            Text(c.title).font(.system(size: 14)).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(c.hint).font(.system(size: 12)).foregroundStyle(i == finder.picked ? .white : Look.dim)
                        }
                        .padding(.horizontal, 12).frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(i == finder.picked ? Look.accent : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(i == finder.picked ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8).padding(.bottom, finder.results.isEmpty ? 0 : 8)
        }
        .foregroundStyle(.white)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Look.card))
        .frame(width: 580, height: 420, alignment: .top)
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in focused = true }
    }
}
