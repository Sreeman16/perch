import SwiftUI

// Perch — turns the notch into a small control panel, and gives other displays a floating one.

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var screens = ""
    private var trust: Timer?
    private var trusted = Access.accessibility

    /// Files can also be dropped on the app or opened with it.
    /// perch://show?title=…&detail=…, perch://timer?minutes=25, perch://add?text=… and perch://open?tab=notes, for scripts and Shortcuts.
    func application(_ app: NSApplication, open urls: [URL]) {
        let f = urls.filter(\.isFileURL)
        if !f.isEmpty {
            Hub.shared.tray.add(f)
            Islands.shared.active?.open(.files)
        }
        for u in urls where u.scheme == "perch" {
            let q = Dictionary(
                (URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                uniquingKeysWith: { a, _ in a })
            switch u.host {
            case "show":
                if let t = q["title"], !t.isEmpty {
                    Islands.shared.show(
                        Toast(symbol: "bubble.left.fill", title: String(t.prefix(80)), detail: q["detail"].map { String($0.prefix(120)) }),
                        for: 4)
                }
            case "timer": if let m = q["minutes"].flatMap(Double.init), (0.1...1440).contains(m) { Hub.shared.timer.start(m * 60) }
            // Only fills in the text. Adding it is up to the person.
            case "add": QuickAdd.shared.show(q["text"].map { String($0.prefix(300)) })
            case "settings": SettingsWindow.show(q["page"].flatMap(Page.init(rawValue:)))
            case "close": Islands.shared.all.forEach { $0.close(animated: true) }
            case "open":
                if let t = q["tab"].flatMap(Tab.init(rawValue:)) {
                    Islands.shared.active?.open(t)
                    Islands.shared.active?.island.pinned = true
                }
            default: break
            }
        }
    }
    func applicationWillTerminate(_ n: Notification) {
        let h = Hub.shared
        Fans.shared.set(nil)
        Approvals.shared.stop()
        Nearby.shared.stop()
        Widgets.shared.spots.flush()
        Widgets.shared.photo.flush()
        Texting.recent.flush()
        Blocker.shared.apps.flush()
        Away.shared.apps.flush()
        Knock.shared.stop()
        Edges.shared.stop()
        Tone.shared.reset()
        Magnifier.shared.stop()
        Follow.shared.stop()
        h.tray.flush()
        Shelves.shared.flush()
        Listening.shared.quit()
        Lid.shared.stop()
        LiveCheck.shared.stopFeeling()
        Cities.shared.list.flush()
        FolderRules.shared.rules.flush()
        Pointer.plain.flush()
        Hyper.stop()
        Mixer.shared.stop()
        Agents.shared.stop()
        h.media.stop()
        Routine.shared.steps.flush()
        Routine.shared.days.flush()
        Medicines.shared.list.flush()
        Medicines.shared.doses.flush()
        h.todos.flush()
        h.notes.flush()
        h.snippets.flush()
        h.colors.flush()
        h.pinned.flush()
        h.launcher.flush()
        h.script.flush()
        h.stocks.symbols.flush()
        h.usage.book.flush()
        h.screenTime.log.flush()
        h.pomodoro.tally.flush()
        if Capture.shared.recording != nil { Capture.shared.record() }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = Self.editMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let i = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: appName)
        i?.isTemplate = true
        item.button?.image = i
        let m = NSMenu()
        m.delegate = self
        item.menu = m

        let h0 = Hub.shared
        wire(h0)
        Islands.shared.rebuild()
        screens = Self.layout()
        HotKeys.update()
        Escape.start()
        WindowMover.shared.update()
        Keys.shared.update()
        MenuBar.shared.update()
        NotchHider.shared.update()
        Ripples.shared.update()
        FloatingPlayer.update()
        Alerts.shared.update()
        Pointer.shared.update()
        LockScreen.shared.update()
        Pet.shared.update()
        Agents.shared.start()
        Approvals.shared.start()
        Nearby.shared.update()
        Widgets.shared.update()
        Meetings.shared.update()
        Blocker.shared.start()
        Away.shared.start()
        FaceUnlock.shared.update()
        Everything.extras()
        Sales.shared.update()
        Sync.shared.update()
        Intake.sweep(keeping: h0.tray.files)
        // Permission can be given while Perch is running; pick it up without a restart.
        trust = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let now = Access.accessibility
                if now != self?.trusted {
                    self?.trusted = now
                    Keys.shared.update()
                    Pointer.shared.update()
                }
                Alerts.shared.update()
            }
        }
        trust?.tolerance = 2
        Updater.start()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                let now = Self.layout()
                if now != self?.screens {
                    self?.screens = now
                    Islands.shared.rebuild()
                    Monitors.shared.update()
                }
            }
        }
        // For trying a new build: open Perch.app --args --try /path/to/report.json
        if let n = CommandLine.arguments.firstIndex(of: "--try"), n + 1 < CommandLine.arguments.count {
            let to = URL(fileURLWithPath: CommandLine.arguments[n + 1])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await LiveCheck.shared.run()
                try? LiveCheck.shared.report.write(to: to)
            }
        }
        if !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    Islands.shared.show(
                        Toast(
                            symbol: "hand.wave.fill", title: "\(appName) lives up here", detail: "Point at the notch, or click to open",
                            color: Look.accent), for: 6)
                }
            }
        }
    }
    private static func layout() -> String { NSScreen.screens.map { "\($0.frame)\($0.safeAreaInsets.top)" }.joined() }

    private func wire(_ h: Hub) {
        h.sound.onVolume = { [sound = h.sound] in
            guard Prefs.showSound else { return }
            let off = sound.muted || sound.volume < 0.005
            Islands.shared.show(
                Toast(
                    symbol: off
                        ? "speaker.slash.fill"
                        : sound.volume < 0.34 ? "speaker.wave.1.fill" : sound.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill",
                    title: "Volume", level: off ? 0 : Double(sound.volume)), for: 1.4)
        }
        h.sound.onOutput = { n in
            Mixer.shared.outputChanged()
            if Prefs.showSound {
                Islands.shared.show(
                    Toast(
                        symbol: n.localizedCaseInsensitiveContains("airpods") ? "airpods" : "hifispeaker.fill", title: n,
                        detail: "Sound plays here now"))
            }
        }
        h.battery.onPlug = { [b = h.battery] on in
            if Prefs.showPower {
                Islands.shared.show(
                    Toast(
                        symbol: on ? "bolt.fill" : "battery.75percent", title: on ? "Plugged in" : "On battery",
                        detail: b.percent.map { "\($0)%" }, color: on ? .green : .white))
            }
        }
        h.battery.onLow = { p in
            if Prefs.showPower {
                Islands.shared.show(
                    Toast(symbol: "battery.25percent", title: "Battery low", detail: "\(p)% left", color: Look.accent), for: 5)
            }
        }
        h.timer.onDone = { t in
            NSSound(named: "Glass")?.play()
            let was = h.pomodoro.phase
            h.pomodoro.finished(h.timer)
            Islands.shared.show(
                Toast(
                    symbol: "bell.fill", title: was == nil ? "Time’s up" : was == .focus ? "Take a break" : "Back to work",
                    detail: was == nil ? "\(clock(t)) timer finished" : "\(Int(h.timer.total / 60)) minutes", color: Look.accent,
                    tab: .timer), for: 8)
        }
        h.media.onTrack = { [l = h.lyrics] in l.load($0) }
        h.clips.onCopy = { c in
            if Prefs.showCopies {
                Islands.shared.show(Toast(symbol: "list.clipboard.fill", title: "Copied", detail: c.title, color: .purple, tab: .clipboard))
            }
        }
        h.media.start()
        h.sound.start()
        h.battery.start()
        h.clips.update()
        h.weather.refresh()
        h.agenda.refresh()
        h.screenTime.update()
        h.watchers.start()
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ s: Selector, _ k: String = "") {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: k)
            i.target = self
            m.addItem(i)
        }
        add("Open \(appName)", #selector(openIt))
        add("Search…", #selector(search))
        add("Quick Add…", #selector(quickAdd))
        add("Files", #selector(files))
        m.addItem(.separator())
        add("Settings…", #selector(settings), ",")
        if Updater.isConfigured { add("Check for Updates…", #selector(update)) }
        m.addItem(.separator())
        add("Quit \(appName)", #selector(quit), "q")
    }
    @objc private func openIt() {
        Islands.shared.active?.open()
        Islands.shared.active?.island.pinned = true
    }
    @objc private func files() {
        Islands.shared.active?.open(.files)
        Islands.shared.active?.island.pinned = true
    }
    @objc private func search() { Palette.shared.show() }
    @objc private func quickAdd() { QuickAdd.shared.show() }
    @objc private func settings() { SettingsWindow.show() }
    @objc private func update() { Updater.check(quiet: false) }
    @objc private func quit() { NSApp.terminate(nil) }

    private static func editMenu() -> NSMenu {
        let main = NSMenu()
        let i = NSMenuItem()
        let e = NSMenu(title: "Edit")
        for (t, a, k) in [
            ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
            ("Select All", #selector(NSText.selectAll(_:)), "a"), ("Close", #selector(NSWindow.performClose(_:)), "w"),
        ] { e.addItem(withTitle: t, action: a, keyEquivalent: k) }
        i.submenu = e
        main.addItem(i)
        return main
    }
}

// A short-lived copy that Claude Code starts to ask a question. It never shows a window.
if CommandLine.arguments.contains(Agents.flag) { PermissionClient.run() }
if CommandLine.arguments.contains(TryWindow.flag) { MainActor.assumeIsolated { TryWindow.run() } }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let d = AppDelegate()
    app.delegate = d
    app.setActivationPolicy(.accessory)
    app.run()
}
