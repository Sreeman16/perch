import SwiftUI

/// The tab that is open shows its name; the others are icons.
struct TabButton: View {
    let tab: Tab, on: Bool, action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: tab.symbol).font(.system(size: 11.5, weight: .semibold))
                if on, Prefs.tabName { Text(tab.label).font(.system(size: 12, weight: .semibold)).fixedSize() }
            }
            .padding(.horizontal, on && Prefs.tabName ? 9 : 0)
            .frame(minWidth: 24, minHeight: 26, maxHeight: 26)
            .foregroundStyle(on || over ? .white : Look.dim)
            .background(Capsule().fill(on ? Color(white: 0.27) : .clear)).contentShape(Capsule())
        }
        .buttonStyle(.plain).onHover { over = $0 }.help(tab.label).accessibilityLabel(tab.label).accessibilityAddTraits(
            on ? .isSelected : [])
    }
}

struct OpenPanel: View {
    @ObservedObject var island: Island
    @ObservedObject var media: Media
    @ObservedObject var timer: Countdown
    let act: (IslandController.Act) -> Void
    @ObservedObject private var awake = Hub.shared.awake
    @ObservedObject private var sound = Hub.shared.sound

    var body: some View {
        VStack(spacing: 0) {
            // Tabs on the left of the camera, switches on the right.
            HStack(spacing: 4) {
                HStack(spacing: 0) {
                    ForEach(Tab.header, id: \.self) { t in
                        // A tool that is open takes the place of the grid, which stays one click away.
                        let tool = t == .tools && !Tab.header.contains(island.tab)
                        TabButton(tab: tool ? island.tab : t, on: tool || island.tab == t) { act(.tab(t)) }
                    }
                }
                .background(Capsule().fill(Look.card))
                Spacer(minLength: 0)
                if let n = island.notice {
                    Text(n).font(.system(size: 12, weight: .semibold)).foregroundStyle(.green).fixedSize().transition(.opacity)
                } else {
                    if Prefs.headerButton("shot") { Round("camera.viewfinder", "Screenshot", side: 26) { Capture.shared.screenshot() } }
                    if Prefs.headerButton("awake") {
                        Round(
                            awake.on ? "cup.and.saucer.fill" : "cup.and.saucer", awake.on ? "Let the Mac sleep" : "Keep the Mac awake",
                            on: awake.on, side: 26
                        ) { awake.toggle() }
                    }
                    if Prefs.headerButton("mic") {
                        Round(
                            sound.micMuted ? "mic.slash.fill" : "mic.fill", sound.micMuted ? "Turn microphone on" : "Mute microphone",
                            on: sound.micMuted, side: 26
                        ) { if !sound.toggleMic() { NSSound.beep() } }
                    }
                }
                if Prefs.headerButton("search") {
                    Round("magnifyingglass", "Search (⌃⌥Space)", side: 26) {
                        act(.close)
                        Palette.shared.show()
                    }
                }
                Round("pin.fill", island.pinned ? "Unpin" : "Keep open", on: island.pinned, side: 26) { island.pinned.toggle() }
                if Prefs.headerButton("lock") {
                    Round("lock.fill", "Lock the Mac", side: 26) {
                        act(.close)
                        Switches.lock()
                    }
                }
                Round("gearshape.fill", "Settings", side: 26) {
                    act(.close)
                    SettingsWindow.show()
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, island.hasNotch ? 3 : 6)
            .frame(height: max(island.notch.height, 32))

            Group {
                switch island.tab {
                case .home: Home(media: media, timer: timer, act: act)
                case .music: MusicTab(media: media)
                case .timer: TimerTab(timer: timer)
                case .files: FilesTab(island: island, act: act)
                case .clipboard: ClipTab(act: act)
                case .mirror: MirrorTab()
                case .quick: QuickTab(act: act)
                case .tools: ToolsTab(act: act)
                case .calendar: CalendarTab()
                case .reminders: TasksTab()
                case .todo: TodoTab()
                case .routine: RoutineTab()
                case .medicine: MedicineTab()
                case .notes: NotesTab()
                case .calculator: CalculatorTab()
                case .emoji: EmojiTab()
                case .translate: TranslateTab()
                case .ask: AskTab()
                case .web: WebTab(act: act)
                case .launcher: LauncherTab(act: act)
                case .shortcuts: ShortcutsTab()
                case .terminal: TerminalTab()
                case .snippets: SnippetsTab()
                case .windows: WindowsTab(act: act)
                case .stocks: StocksTab()
                case .usage: UsageTab()
                case .activity: ActivityTab()
                case .devices: DevicesTab()
                case .prompter: PrompterTab(island: island)
                case .alerts: AlertsTab()
                case .mixer: MixerTab()
                case .uninstall: UninstallTab()
                case .power: PowerTab()
                case .nearby: NearbyTab()
                case .widgets: WidgetsTab()
                case .message: MessageTab()
                case .licenses: LicensesTab()
                case .issues: IssuesTab()
                case .house: SmartHomeTab()
                case .world: WorldTab()
                case .sales: SalesTab()
                case .displays: DisplaysTab()
                case .listening: ListeningTab()
                case .ports: PortsTab()
                case .updates: UpdatesTab(act: act)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct NothingPlaying: View {
    var body: some View {
        Empty(
            symbol: "music.note", title: Hub.shared.media.broken ? "macOS isn’t sharing what’s playing" : "Nothing playing",
            detail: "Music, podcasts and videos from any app appear here.")
    }
}
