import Combine
import ServiceManagement
import SwiftUI

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    static func show(_ page: Page? = nil) {
        if let page { SettingsView.go.page = page }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "\(appName) Settings"
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    static var current: NSWindow? { window }
}

enum Page: String, CaseIterable, Identifiable {
    case notch, appearance, files, controls, connections, pointer, face, music, messages, windows, keyboard, clipboard, timer, capture,
        weather, permissions, tryIt
    var id: String { rawValue }
    var label: String { self == .face ? "Face Unlock" : self == .tryIt ? "Try It" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var symbol: String {
        [
            "tryIt": "checkmark.circle", "appearance": "paintbrush", "files": "tray.full", "controls": "hand.tap", "connections": "link",
            "pointer": "cursorarrow", "notch": "rectangle.topthird.inset.filled", "face": "faceid", "music": "music.note",
            "messages": "bell.fill", "windows": "rectangle.split.2x1", "keyboard": "keyboard", "clipboard": "list.clipboard",
            "timer": "timer", "capture": "camera.viewfinder", "weather": "cloud.sun.fill", "permissions": "hand.raised.fill",
        ][rawValue]!
    }
}

/// A switch that saves itself and tells the part of the app that uses it.
struct Switch: View {
    let title: String, detail: String?, then: () -> Void
    @AppStorage private var on: Bool
    init(_ t: String, _ key: String, _ start: Bool, _ detail: String? = nil, then: @escaping () -> Void = {}) {
        title = t
        self.detail = detail
        self.then = then
        _on = AppStorage(wrappedValue: start, key)
    }
    var body: some View {
        Toggle(isOn: $on) {
            Text(title)
            if let detail { Text(detail) }
        }.onChange(of: on) { then() }
    }
}

struct SettingsView: View {
    @MainActor final class Go: ObservableObject { @Published var page = Page.notch }
    @MainActor static let go = Go()
    @ObservedObject private var here = SettingsView.go
    private var page: Page {
        get { here.page }
        nonmutating set { here.page = newValue }
    }
    init(page: Page? = nil) { if let page { SettingsView.go.page = page } }
    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { page }, set: { page = $0 ?? page })) { p in
                Label(p.label, systemImage: p.symbol).tag(p)
            }.navigationSplitViewColumnWidth(180)
        } detail: {
            Form { SettingsPage(page: page) }.formStyle(.grouped).navigationTitle(page.label)
        }
        .frame(width: 740, height: 600)
    }
}

struct SettingsPage: View {
    let page: Page
    @AppStorage("city") private var city = ""
    @AppStorage("fahrenheit") private var fahrenheit = Prefs.fahrenheit
    @AppStorage("focusMinutes") private var focus = 25.0
    @AppStorage("breakMinutes") private var rest = 5.0
    @AppStorage("standMinutes") private var stand = 60.0
    @AppStorage("medicineEarly") private var early = 7.0
    @AppStorage("fullLevel") private var full = 100.0
    @AppStorage("autoUpdate") private var autoUpdate = true
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var tick = 0
    @State private var copied = false
    @AppStorage("agentAlerts") private var agents = false
    @AppStorage("agentApprove") private var approve = false
    @ObservedObject private var face = FaceUnlock.shared
    @ObservedObject private var away = Away.shared
    @ObservedObject private var blocker = Blocker.shared
    private var keys: () -> Void { { Keys.shared.update() } }

    var body: some View {
        switch page {
        case .notch:
            Section {
                Switch("Show on every display", "allDisplays", true, "Displays without a notch get a small floating pill.") {
                    Islands.shared.rebuild()
                }
                if NSScreen.screens.count > 1 {
                    ForEach(NSScreen.screens.map(\.localizedName), id: \.self) { n in
                        Toggle(
                            "Show on \(n)",
                            isOn: Binding(
                                get: { !Prefs.hiddenDisplays.contains(n) },
                                set: { on in
                                    var h = Prefs.hiddenDisplays
                                    if on { h.remove(n) } else { h.insert(n) }
                                    Prefs.d.set(h.sorted().joined(separator: "\n"), forKey: "hiddenDisplays")
                                    tick += 1
                                    Islands.shared.rebuild()
                                }))
                    }
                }
                Switch("Open by pointing", "openOnHover", false, "Otherwise pointing shows a preview, and a click opens the panel.")
                Switch("Invisible until you point at it", "invisible", false)
                Switch("Hide the camera notch", "hideNotch", false, "Turns the menu bar strip black so the notch blends in.") {
                    NotchHider.shared.update()
                }
            }
            Section {
                ForEach(away.apps.value, id: \.self) { b in
                    LabeledContent(Blocker.name(b)) {
                        Button("Remove") {
                            away.apps.value.removeAll { $0 == b }
                            away.objectWillChange.send()
                            away.apply()
                        }
                    }
                }
                Button("Add Apps…") { away.add() }
            } header: {
                Text("Hide Perch in these apps")
            } footer: {
                Text("Perch disappears from every display while one of them is in front.").font(.system(size: 12)).foregroundStyle(
                    .secondary)
            }
            Section {
                Switch(
                    "Hide menu bar icons", "hideIcons", false,
                    "Adds an arrow and a line to the menu bar. Hold ⌘ and drag icons to the left of the line, then click the arrow."
                ) { MenuBar.shared.update() }
                Switch("Weather, battery and music on the lock screen", "lockWidgets", false) { LockScreen.shared.update() }
                Switch("Play a sound when locking and unlocking", "lockSounds", false) { LockScreen.shared.update() }
                Switch("Pet bird", "pet", false, "Hops along the bottom of the screen and sleeps when you’re away.") { Pet.shared.update() }
                Switch("Count screen time", "screenTime", false, "Today’s totals only, on this Mac.") { Hub.shared.screenTime.update() }
            }
            Section {
                Toggle("Open at login", isOn: $atLogin).onChange(of: atLogin) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
                        atLogin = SMAppService.mainApp.status == .enabled
                    }
                }
                if Updater.isConfigured { Toggle("Check for updates every day", isOn: $autoUpdate) }
                LabeledContent("Settings file") {
                    Button("Export…") { Backup.save() }
                    Button("Import…") { Backup.restore() }
                }
                LabeledContent("Search apps and commands") { Text("⌃⌥Space") }
            }
        case .appearance: AppearancePage()
        case .files: FilesPage()
        case .controls: ControlsPage()
        case .connections: ConnectionsPage()
        case .pointer: PointerPage()
        case .face:
            if !Face.supported {
                Text("This version of macOS doesn’t have what Face Unlock needs.")
            } else {
                Section {
                    LabeledContent {
                        if FaceUnlock.isSetUp {
                            Button("Set Up Again") { FaceSetup.show() }
                            Button("Remove", role: .destructive) { face.forget() }
                        } else {
                            Button("Set Up") { FaceSetup.show() }
                        }
                    } label: {
                        Text("Unlock with your face")
                        Text(
                            {
                                if case .paused(let s) = face.state { return s }
                                return FaceUnlock.isSetUp ? "On" : "Off"
                            }())
                    }
                } footer: {
                    Text(
                        "Your Mac password is kept in this Mac’s keychain and typed at the lock screen when your face matches. Any program that gets control of your account could go after it, so Touch ID stays the safer choice. A blink is needed, and every three days you unlock once by hand. Touch a key or the mouse at the lock screen to start."
                    )
                }
            }
        case .music:
            Switch("Show the song title beside the notch", "songTitle", true, "Turn off if it covers menus or menu bar icons.") {
                Islands.shared.rebuild()
            }
            Switch("Synced lyrics", "lyrics", false, "Sends the song’s title and artist to lrclib.net.") {
                Hub.shared.lyrics.load(Hub.shared.media.track)
                LyricsBar.update()
            }
            Switch(
                "Lyrics on the desktop", "desktopLyrics", false, "Near the bottom of the screen while a song plays. Needs synced lyrics."
            ) { LyricsBar.update() }
            Switch("Remember what I play", "listening", false, "Kept only on this Mac. See it under Tools, Listening.") {
                Listening.shared.update()
            }
            Switch("Floating player", "floatingPlayer", false, "A small player that stays above other windows. Drag it anywhere.") {
                FloatingPlayer.update()
            }
        case .messages:
            Section {
                Switch(
                    "Notifications and calls from other apps", "mirrorAlerts", true,
                    "Needs Accessibility. Read from the banners macOS shows and never saved."
                ) { Alerts.shared.update() }
                Toggle(
                    isOn: Binding(
                        get: { agents },
                        set: { on in
                            agents = on
                            if !Agents.shared.install(on) {
                                agents = !on
                                Agents.shared.start()
                                showAlert("Claude Code’s settings couldn’t be changed", "Check that ~/.claude/settings.json is valid.")
                            }
                        })
                ) {
                    Text("Claude Code")
                    Text("Says when Claude finishes or is waiting. Adds a hook to ~/.claude/settings.json and keeps a copy of the file.")
                }
                Toggle(
                    isOn: Binding(
                        get: { approve },
                        set: { on in
                            approve = on
                            if !Agents.shared.install(agents, approve: on) {
                                approve = !on
                                Approvals.shared.start()
                                showAlert("Claude Code’s settings couldn’t be changed", "Check that ~/.claude/settings.json is valid.")
                            }
                        })
                ) {
                    Text("Answer Claude Code’s permission requests here")
                    Text(
                        "Shows exactly what would run, with Deny and Allow Once. After a minute without an answer, Claude Code decides as usual."
                    )
                }
            }
            Section {
                Switch("Cover the screen when a meeting starts", "fullAlert", false, "Only events with a link to join.") {
                    Meetings.shared.update()
                }
                Switch("Next event in the menu bar", "nextInMenuBar", false) { Meetings.shared.update() }
            }
            Section {
                Switch("Volume and sound output", "showSound", true)
                Switch("Replace the macOS volume and brightness pop-up", "replaceHUD", true, "Needs Accessibility.", then: keys)
                Switch("Caps Lock", "showCaps", true, "Needs Accessibility.", then: keys)
            }
            Section {
                Switch("Charging and low battery", "showPower", true)
                LabeledContent("Say when charged to") { Stepper("\(Int(full))%", value: $full, in: 50...100, step: 5) }
                Switch("Busy processor and full disk", "showWarnings", true)
                Switch("Drives", "showDrives", true)
                Switch("Finished downloads", "showDownloads", false, "Also adds them to Files. macOS asks for access to Downloads.") {
                    Hub.shared.watchers.update()
                }
            }
            Section {
                Switch("Camera turning on or off", "showCamera", true)
                Switch("Events about to start", "eventAlerts", true, "Five minutes before, with a link to join.")
                Switch("Changing desktops", "showSpaces", false)
                Switch("VPN connecting or disconnecting", "showVPN", true)
                Switch("Xcode builds", "showBuilds", true, "Says whether it worked, with errors, warnings and time.") {
                    Builds.shared.update()
                }
                LabeledContent {
                    Button("Copy Setup Line") {
                        let b = NSPasteboard.general
                        b.clearContents()
                        b.setString(LongCommands.line, forType: .string)
                        copied = true
                    }
                } label: {
                    Text("Long Terminal commands")
                    Text(
                        copied
                            ? "Copied. Paste it at the end of the .zshrc file in your home folder, then open a new Terminal window."
                            : "Says when a command that took over 10 seconds is done.")
                }
            }
        case .windows:
            Switch("Drag a window to the notch to place it", "snapToNotch", true, "Needs Accessibility.") { WindowMover.shared.update() }
            Switch("Place windows with ⌃⌥ and the arrow keys", "snapKeys", false, "Left half, right half, fill and center.") {
                HotKeys.update()
            }
            Switch("Switch windows with ⌥Tab", "switcher", false, "Shows every window, not only apps.") { HotKeys.update() }
            Switch(
                "Move a window from anywhere", "dragAnywhere", false,
                "Hold ⌃⌥ and drag to move it, or right-drag to resize it. Needs Accessibility."
            ) { Pointer.shared.update() }
            Switch("App wheel with ⌃⌥A", "wheel", false, "The first eight apps in Launcher, around the pointer.") { HotKeys.update() }
        case .keyboard:
            Section {
                Switch("Hold ⌘Q to quit", "holdToQuit", false, "Prevents closing an app by accident.", then: keys)
                Switch("Use Caps Lock as ⌃⌥⇧⌘", "hyper", false, "Hold it with another key for shortcuts no app uses.", then: keys)
                Switch("Dictate with ⌃⌥D", "dictation", false, "Speak, and it’s typed into the app in front. Understood on this Mac.") {
                    HotKeys.update()
                }
                Switch("Paste as plain text with ⌃⌥V", "plainPaste", false) { HotKeys.update() }
                Switch("Expand snippets as you type", "expandSnippets", true, "Snippets are in the Tools tab.", then: keys)
                Switch(
                    "Work with selected text with ⌃⌥R", "textActions", true,
                    "Copy, search, look up, translate or rewrite. Rewriting happens on this Mac."
                ) { HotKeys.update() }
                Switch("Offer it whenever I select text", "textActionsAuto", false) { TextActions.shared.update() }
                Switch(
                    "Show shortcuts you press", "showKeys", false, "Only combinations with ⌘, ⌃ or ⌥. Plain typing is never shown.",
                    then: keys)
                Switch("Typing sounds", "typingSounds", false, then: keys)
            } footer: {
                Text("These need Accessibility. What you type is never saved or sent, and password fields are ignored.")
            }
        case .clipboard:
            Switch(
                "Keep a clipboard history", "clipboard", false,
                "The last \(Clips.limit) copies, on this Mac only, forgotten when you quit. Pinned copies stay. Private copies from password managers are skipped."
            ) { Hub.shared.clips.update() }
            Switch("Show a message for each copy", "showCopies", true)
            Switch("Remove tracking from copied links", "cleanLinks", false, "Takes out parts such as utm_source while history is on.")
        case .timer:
            Section("Pomodoro") {
                LabeledContent("Focus") { Stepper("\(Int(focus)) min", value: $focus, in: 5...120, step: 5) }
                LabeledContent("Break") { Stepper("\(Int(rest)) min", value: $rest, in: 1...30) }
            }
            Section("Reminders") {
                Switch("Look away every 20 minutes", "lookAway", false) { Hub.shared.watchers.update() }
                Switch("Stand up", "standUp", false) { Hub.shared.watchers.update() }
                LabeledContent("Stand up every") { Stepper("\(Int(stand)) min", value: $stand, in: 15...180, step: 15) }.onChange(of: stand)
                { Hub.shared.watchers.update() }
                Switch("Drink water every 90 minutes", "drinkWater", false) { Hub.shared.watchers.update() }
            }
            Section("Daily routine") {
                Switch("Play a sound with each reminder", "routineSound", true)
                Switch("Show reminders where \(appName) is hidden", "routineOver", true, "Also over full-screen apps.")
                Switch("Remind me of Todoist tasks with a time", "todoistRemind", true) { Routine.shared.update() }
                Button("Try a Reminder") { Routine.shared.sample() }
            }
            Section("Medicine") {
                Switch("Show names in reminders", "medicineNames", true, "Off, they only say it’s time for your medicine.")
                LabeledContent("Say when one runs out") { Stepper("\(Int(early)) days before", value: $early, in: 1...30) }
            }
            Section("Quick add") {
                Switch(
                    "Add a task with ⌃⌥N", "quickAdd", true, "Type “Call the bank tomorrow 4pm” in any app. English dates are understood."
                ) {
                    HotKeys.update()
                }
            }
            Section("Hidden while you focus") {
                ForEach(blocker.apps.value, id: \.self) { b in
                    LabeledContent(Blocker.name(b)) {
                        Button("Remove") {
                            blocker.apps.value.removeAll { $0 == b }
                            blocker.objectWillChange.send()
                        }
                    }
                }
                Button("Add Apps…") { blocker.add() }
            }
        case .capture:
            Switch("Mark up each screenshot", "markUp", false, "Opens an editor with arrows, boxes, text and a way to hide things.")
            WatermarkSettings()
            LabeledContent("Saved in") { Button("Pictures/\(appName)") { NSWorkspace.shared.open(Capture.folder) } }
        case .weather:
            TextField("City", text: $city, prompt: Text("Off")).onSubmit { Hub.shared.weather.refresh() }
            Picker("Temperature", selection: $fahrenheit) {
                Text("Celsius").tag(false)
                Text("Fahrenheit").tag(true)
            }.onChange(of: fahrenheit) { Hub.shared.weather.refresh() }
            Text("Only the city name is sent, to open-meteo.com.").font(.callout).foregroundStyle(.secondary)
        case .tryIt: TryPage()
        case .permissions:
            Section {
                permission("Accessibility", "Windows, volume and brightness keys, snippets", Access.accessibility) {
                    Access.askAccessibility()
                }
                permission("Screen Recording", "Screenshots, recordings, copying text", Access.screen) { Access.askScreen() }
                if Mixer.supported {
                    permission("System Audio Recording", "Volume for each app", Mixer.allowed) {
                        Mixer.ask { if !$0 { Access.open("AudioCapture") } }
                    }
                }
                permission("Calendar", "Your next event and the week ahead", Hub.shared.agenda.allowed) { Hub.shared.agenda.ask() }
                permission("Reminders", "Your Apple Reminders", Hub.shared.reminders.allowed) { Hub.shared.reminders.ask() }
            } footer: {
                Text(
                    "macOS asks about the camera, microphone, speech, local network and Messages the first time you use something that needs them."
                )
            }
            .id(tick).onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in tick += 1 }
        }
    }
    private func permission(_ n: String, _ d: String, _ ok: Bool, _ f: @escaping () -> Void) -> some View {
        LabeledContent {
            if ok { Label("Allowed", systemImage: "checkmark").foregroundStyle(.green) } else { Button("Allow", action: f) }
        } label: {
            Text(n)
            Text(d)
        }
    }
}

/// Added to the shell's own setup by the person. Only the first word of the command is passed on, on this Mac.
enum LongCommands {
    static let line = #"""
        perch_start() { perch_t=$SECONDS; perch_c=${${1%% *}//[^A-Za-z0-9._-]/} }; perch_end() { local s=$?; if [[ -n $perch_t ]]; then local d=$((SECONDS-perch_t)); if (( d >= 10 )); then local w="Finished"; (( s )) && w="Failed"; open -g "perch://show?title=${w}%3A%20${perch_c}&detail=After%20${d}%20seconds"; fi; fi; unset perch_t }; autoload -Uz add-zsh-hook; add-zsh-hook preexec perch_start; add-zsh-hook precmd perch_end
        """#
}
