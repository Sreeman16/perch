import AVFoundation
import Carbon.HIToolbox
import SwiftUI

/// Tries each part of Perch on this Mac, with Perch's own permissions, and puts everything back afterwards.
struct Tried: Identifiable, Equatable {
    enum State: String { case works, needs, failed }
    var id: String { name }
    let name: String, state: State, detail: String
}

@MainActor
final class LiveCheck: ObservableObject {
    static let shared = LiveCheck()
    @Published private(set) var results: [Tried] = []
    @Published private(set) var doing: String?
    /// The things only a hand can do.
    @Published private(set) var trying: String?
    @Published private(set) var felt: [String: String] = [:]
    private var reader: Knock.Reader?, end: DispatchWorkItem?

    private func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    private func until(_ s: Double, _ f: () -> Bool) async -> Bool {
        let e = Date().addingTimeInterval(s)
        while Date() < e {
            if f() { return true }
            await pause(0.1)
        }
        return f()
    }

    func run() async {
        guard doing == nil else { return }
        results = []
        let h = Hub.shared
        func step(_ n: String, _ f: () async -> (Tried.State, String)) async {
            doing = n
            let r = await f()
            results.append(Tried(name: n, state: r.0, detail: r.1))
        }
        func yes(_ ok: Bool, _ a: String, _ b: String) -> (Tried.State, String) { ok ? (.works, a) : (.failed, b) }

        await step("Built-in brightness") {
            guard let d = Switches.builtIn, let a = Switches.brightness(d) else { return (.needs, "The built-in display is off") }
            let to = a > 0.5 ? a - 0.04 : a + 0.04
            Switches.setBrightness(to, d)
            await pause(0.6)
            let b = Switches.brightness(d) ?? a
            Switches.setBrightness(a, d)
            await pause(0.4)
            return yes(abs(b - to) < 0.02, "Changed and put back", "The display didn’t follow")
        }
        await step("External display brightness") {
            let x = Tone.displays().filter { !$0.builtIn }
            guard !x.isEmpty else { return (.needs, "No other display is connected") }
            var seen = false
            Monitors.shared.update { seen = true }
            _ = await until(6) { seen }
            var said: [String] = []
            var ok = true
            for d in x {
                guard let a = Monitors.shared.level[d.id] else {
                    ok = false
                    said.append("\(d.name) doesn’t answer")
                    continue
                }
                let to = a > 0.5 ? a - 0.05 : a + 0.05
                Monitors.shared.set(to, d.id)
                await pause(0.5)
                let b = await Monitors.shared.ask(d.id) ?? -1
                Monitors.shared.set(a, d.id)
                await pause(0.3)
                let good = abs(b - to) < 0.02
                ok = ok && good
                said.append(good ? "\(d.name) changed and was put back" : "\(d.name) didn’t follow")
            }
            return (ok ? .works : .failed, said.joined(separator: ", "))
        }
        await step("Extra brightness") {
            guard Tone.shared.boost == 0 else { return (.works, "On now") }
            func room() -> CGFloat {
                NSScreen.screens.filter { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.5 }.map(
                    \.maximumExtendedDynamicRangeColorComponentValue
                ).max() ?? 0
            }
            guard room() > 0 else { return (.needs, "No display here can go brighter") }
            Tone.shared.setBoost(0.01)
            let up = await until(6) { room() > 1.05 }
            let r = room()
            Tone.shared.setBoost(0)
            return yes(up, String(format: "Can go %.1f times brighter now", Double(min(r, 1.6))), "The brighter range didn’t open")
        }
        await step("Volume") {
            let s = h.sound
            guard s.adjustable else { return (.needs, "\(s.output) has no volume of its own") }
            let a = s.volume
            let to = a > 0.5 ? a - 0.04 : a + 0.04
            s.setVolume(to)
            await pause(0.4)
            let b = s.volume
            s.setVolume(a)
            return yes(abs(b - to) < 0.03, "Changed and put back", "The volume didn’t follow")
        }
        await step("Now Playing") {
            yes(
                !h.media.broken, h.media.track.map { _ in "Sees what’s playing" } ?? "Connected, nothing is playing",
                "macOS isn’t sharing what’s playing")
        }
        await step("Motion sensor") {
            if Prefs.knock { return (.works, "On, listening for knocks") }
            guard Knock.Reader.present, let r = Knock.Reader(level: 1, { _ in }) else { return (.needs, "This Mac has no motion sensor") }
            r.start()
            let ok = await until(4) { r.readings > 100 }
            r.stop()
            return yes(ok, "Answers", "Gave no readings")
        }
        await step("Fans") {
            Fans.shared.refresh()
            let f = Fans.shared.fans
            return f.isEmpty
                ? (.needs, "This Mac has no fans")
                : Fans.installed ? (.works, "Read, and the helper is installed") : (.needs, "Read. Speeding them up needs the helper.")
        }
        await step("Magnifier") {
            guard Access.screen else { return (.needs, "Needs Screen Recording") }
            if Magnifier.shared.on { return (.works, "On now") }
            Magnifier.shared.toggle()
            let ok = await until(6) { Magnifier.shared.showing }
            Magnifier.shared.stop()
            return yes(ok, "Showed the screen enlarged", "No picture arrived")
        }
        await step("Opening the notch") {
            guard let i = Islands.shared.active, !i.opened else { return (.needs, "It’s open. Close it and try again.") }
            var slowest = 0.0
            i.island.pinned = true
            for _ in 0..<3 {
                let a = ProcessInfo.processInfo.systemUptime
                i.open()
                await pause(0.01)
                slowest = max(slowest, ProcessInfo.processInfo.systemUptime - a - 0.01)
                await pause(0.7)
                i.close(animated: true)
                await pause(0.7)
            }
            return yes(slowest < 0.15, "Opens in \(Int(slowest * 1000)) ms", "Took \(Int(slowest * 1000)) ms, which feels slow")
        }
        await step("Esc") {
            guard Access.accessibility else { return (.needs, "Needs Accessibility") }
            // Presses the real key, only while Perch has it, so no other app sees it.
            var why: [String] = []
            @MainActor func esc(_ what: String, _ gone: @MainActor () -> Bool) async -> Bool {
                guard await until(3, { Escape.armed }) else {
                    why.append("\(what): Perch didn’t take the key (\(Escape.state))")
                    return false
                }
                Keys.press(kVK_Escape)
                if await until(3, gone) { return true }
                why.append("\(what): still open (\(Escape.state))")
                return false
            }
            guard !Escape.needed else { return (.needs, "Something of Perch’s is open. Close it and try again.") }
            if Access.screen {
                Magnifier.shared.toggle()
                if !(await esc("magnifier") { !Magnifier.shared.on }) {
                    Magnifier.shared.stop()
                }
            }
            Spotlight.shared.toggle()
            if !(await esc("spotlight") { !Spotlight.shared.on }) {
                Spotlight.shared.toggle()
            }
            Palette.shared.show()
            if !(await esc("command search") { Palette.shared.panel?.isVisible != true }) {
                Palette.shared.hide()
            }
            await pause(0.3)
            Islands.shared.all.forEach { $0.hideToast() }
            // Pinned, or it closes by itself when the pointer is somewhere else.
            Islands.shared.active?.island.pinned = true
            Islands.shared.active?.open()
            if !(await esc("notch panel") { !Islands.shared.all.contains(where: \.opened) }) {
                Islands.shared.all.forEach { $0.close(animated: true) }
            }
            let given = await until(2) { !Escape.armed }
            if !given { why.append("the key wasn’t given back (\(Escape.state))") }
            return yes(why.isEmpty, "Closed everything, then gave the key back", why.joined(separator: ". "))
        }
        await step("Screenshots") {
            guard Access.screen else { return (.needs, "Needs Screen Recording") }
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("perch-try-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: u) }
            await Shell.run("/usr/sbin/screencapture", ["-x", "-R0,0,8,8", u.path])
            return yes(FileManager.default.fileExists(atPath: u.path), "Took one and deleted it", "macOS didn’t make the picture")
        }
        await step("Moving windows") {
            guard Access.accessibility else { return (.needs, "Needs Accessibility") }
            // A second copy shows a small window, so this moves another app's window just as in daily use.
            guard let me = Bundle.main.executableURL else { return (.failed, "Couldn’t open a window to move") }
            let p = Process()
            p.executableURL = me
            p.arguments = [TryWindow.flag]
            guard (try? p.run()) != nil else { return (.failed, "Couldn’t open a window to move") }
            defer { p.terminate() }
            let app = AXUIElementCreateApplication(p.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 1)
            var w: AXUIElement?
            _ = await until(6) {
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success { w = (v as? [AXUIElement])?.first }
                return w != nil
            }
            guard let w else { return (.failed, "The window couldn’t be found") }
            let to = CGRect(x: 260, y: 260, width: 420, height: 260)
            WindowMover.place(w, to)
            await pause(0.4)
            let at = WindowMover.value(w, kAXPositionAttribute, .cgPoint, CGPoint.zero)
            let size = WindowMover.value(w, kAXSizeAttribute, .cgSize, CGSize.zero)
            return yes(at == to.origin && size == to.size, "Moved and resized a small window", "The window didn’t move")
        }
        await step("Volume and brightness keys, snippets") {
            Access.accessibility
                ? yes(Keys.shared.listening, "Listening for keys", "macOS refused to share the keys") : (.needs, "Needs Accessibility")
        }
        await step("Messages from other apps") {
            Access.accessibility ? (.works, "Can read banners as they appear") : (.needs, "Needs Accessibility")
        }
        await step("Calendar") { h.agenda.allowed ? (.works, "\(h.agenda.week.count) events this week") : (.needs, "Needs Calendar") }
        await step("Reminders") { h.reminders.allowed ? (.works, "Allowed") : (.needs, "Needs Reminders") }
        await step("Camera") {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: return (.works, "Allowed")
            default: return (.needs, "macOS asks when you open Mirror or set up Face Unlock")
            }
        }
        await step("Rewriting text") {
            guard Rewrite.available else { return (.needs, "Turn on Apple Intelligence in System Settings") }
            let r = try? await Rewrite.fix.run("i has two apple")
            return yes(r?.contains("two apples") == true, "Corrected a sentence on this Mac", "Gave no usable answer")
        }
        await step("Weather") {
            let w = try? await Weather.load("London", fahrenheit: false)
            return yes(w != nil, "Loaded", "open-meteo.com didn’t answer")
        }
        await step("Lyrics") {
            yes(!(await Lyrics.fetch("Yesterday", "The Beatles")).isEmpty, "Found timed lyrics", "lrclib.net didn’t answer")
        }
        await step("Shortcuts") {
            let r = await Shell.run("/usr/bin/shortcuts", ["list"])
            return yes(r.code == 0, "\(r.out.split(separator: "\n").count) of yours can run", "Shortcuts didn’t answer")
        }
        await step("Song naming") {
            await SongFinder.ready() ? (.works, "The shortcut is added") : (.needs, "Click Name Song once, then Add Shortcut")
        }
        await step("iCloud Drive") {
            guard Sync.available else { return (.needs, "iCloud Drive is off") }
            let d = Sync.root.appendingPathComponent(appName)
            let r: (Bool, String) = await Task.detached {
                let fm = FileManager.default
                let had = fm.fileExists(atPath: d.path)
                let u = d.appendingPathComponent("Try-\(UUID().uuidString).txt")
                let text = Data("Perch".utf8)
                defer {
                    try? fm.removeItem(at: u)
                    if !had { rmdir(d.path) }
                }  // rmdir only removes an empty folder
                do {
                    try fm.createDirectory(at: d, withIntermediateDirectories: true)
                    try text.write(to: u)
                    return (try Data(contentsOf: u) == text, "")
                } catch { return (false, error.localizedDescription) }
            }.value
            return yes(r.0, "Wrote a file, read it back and deleted it", r.1.isEmpty ? "The file didn’t match" : r.1)
        }
        await step("Accounts") {
            var a: [String] = []
            if Todoist.shared.on { a.append("Todoist") }
            a += Sales.shared.shops.map(\.label)
            a += Tracker.allCases.filter(\.ready).map(\.label)
            return a.isEmpty ? (.needs, "None connected yet") : (.works, a.joined(separator: ", "))
        }
        doing = nil
    }
    var report: Data {
        (try? JSONSerialization.data(
            withJSONObject: results.map { ["name": $0.name, "state": $0.state.rawValue, "detail": $0.detail] }, options: [.prettyPrinted]))
            ?? Data()
    }

    /// Waits up to 20 seconds for a real knock or slide, without running what it is set to do.
    func feel(_ what: String) {
        stopFeeling()
        trying = what
        if what == "knock" {
            reader = Knock.Reader(level: Prefs.knockLevel) { n in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { LiveCheck.shared.got("knock", n == 1 ? "Heard one knock" : "Heard \(n) knocks") }
                }
            }
            reader?.start()
        } else {
            Edges.shared.trial = { s, d in
                LiveCheck.shared.got("edge", "Felt a slide \(d > 0 ? "up" : "down") the \(s == .left ? "left" : "right") edge")
            }
            Edges.shared.update()
        }
        let w = DispatchWorkItem {
            MainActor.assumeIsolated {
                let me = LiveCheck.shared
                if me.felt[what] == nil { me.felt[what] = "Nothing felt. Try again a little harder." }
                me.stopFeeling()
            }
        }
        felt[what] = nil
        end = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: w)
    }
    func got(_ k: String, _ s: String) { felt[k] = s }
    func stopFeeling() {
        end?.cancel()
        end = nil
        reader?.stop()
        reader = nil
        if Edges.shared.trial != nil {
            Edges.shared.trial = nil
            Edges.shared.update()
        }
        trying = nil
    }
}

struct TryPage: View {
    @ObservedObject private var c = LiveCheck.shared
    var body: some View {
        Section("With your hands") {
            feel("knock", "Knock beside the trackpad", "One, two or three times.")
            if Edges.supported { feel("edge", "Slide along a trackpad edge", "One finger, starting right on the edge.") }
        }
        Section {
            LabeledContent {
                Button(c.doing == nil ? "Try Everything" : "Trying…") { Task { await c.run() } }.disabled(c.doing != nil)
            } label: {
                Text("Everything else")
                Text(c.doing ?? "Takes about 20 seconds. Anything it changes is put back.")
            }
            ForEach(c.results) { r in
                LabeledContent {
                    Image(
                        systemName: r.state == .works
                            ? "checkmark.circle.fill" : r.state == .needs ? "arrow.right.circle" : "exclamationmark.triangle.fill"
                    ).foregroundStyle(r.state == .works ? .green : r.state == .needs ? Color.secondary : .orange).accessibilityLabel(
                        r.state == .works ? "Works" : r.state == .needs ? "Needs something" : "Failed")
                } label: {
                    Text(r.name)
                    Text(r.detail)
                }
            }
        }
        if c.results.contains(where: { $0.detail.hasPrefix("Needs ") }) {
            Section { LabeledContent("Some parts wait for a permission") { Button("Permissions") { SettingsWindow.show(.permissions) } } }
        }
    }
    private func feel(_ k: String, _ t: String, _ d: String) -> some View {
        LabeledContent {
            Button(c.trying == k ? "Stop" : "Try") { c.trying == k ? c.stopFeeling() : c.feel(k) }
        } label: {
            Text(t)
            Text(c.felt[k] ?? (c.trying == k ? "Waiting for you" : d))
        }
    }
}

/// The second copy that only shows a window to move. It closes by itself.
enum TryWindow {
    static let flag = "--try-window"
    @MainActor static func run() -> Never {
        let a = NSApplication.shared
        a.setActivationPolicy(.accessory)
        let w = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 320, height: 200), styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        w.title = "\(appName) is trying this window"
        w.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { exit(0) }
        a.run()
        exit(0)
    }
}
