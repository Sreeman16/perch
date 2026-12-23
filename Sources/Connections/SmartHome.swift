import SwiftUI

/// macOS lets no outside app control HomeKit, so each control is one of the person's own shortcuts.
enum SmartHome {
    private static let words: [(String, String)] = [
        ("lights?|lamps?|bulbs?", "lightbulb.fill"), ("doors?|garage|gate", "door.left.hand.closed"), ("locks?|unlock", "lock.fill"),
        ("heat(ing|er)?|thermostat|temperature|warm", "thermometer.medium"), ("fan|ac|air|cool(ing)?", "fan.fill"),
        ("blinds?|curtains?|shades?", "blinds.vertical.closed"), ("tv|movie|cinema", "tv.fill"),
        ("plugs?|sockets?|switch", "powerplug.fill"), ("vacuum|robot", "sparkles"), ("night|bedtime|sleep", "moon.fill"),
        ("morning|wake", "sunrise.fill"), ("leave|leaving|away|arrive|arriving", "figure.walk"),
        ("scene|home|house|kitchen|bedroom|bathroom|living|room|office|porch|garden", "house.fill"),
    ]
    static func symbol(_ n: String) -> String? {
        words.first { n.range(of: "\\b(\($0.0))\\b", options: [.regularExpression, .caseInsensitive]) != nil }?.1
    }
}

struct SmartHomeTab: View {
    @AppStorage("homeAll") private var all = false
    @State private var list: [String]?
    @State private var running: String?
    var body: some View {
        if let l = list {
            let shown = l.filter { all || SmartHome.symbol($0) != nil }
            VStack(spacing: 8) {
                if shown.isEmpty {
                    Empty(
                        symbol: "house.fill", title: "Your home, one click away",
                        detail:
                            "macOS doesn’t let apps control HomeKit directly. In Shortcuts, make one for each scene or light, such as “Lights off”, and it appears here.",
                        button: "Open Shortcuts"
                    ) { NSWorkspace.shared.open(URL(string: "shortcuts://create-shortcut")!) }
                } else {
                    ScrollView(showsIndicators: false) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                            ForEach(shown, id: \.self) { s in
                                Tile(symbol: SmartHome.symbol(s) ?? "square.2.layers.3d", label: s, on: running == s) { run(s) }
                            }
                        }
                    }
                }
                HStack {
                    Spacer()
                    Pill(all ? "Only Home Shortcuts" : "Show Every Shortcut") { all.toggle() }
                }
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).task {
                list = await Shell.run("/usr/bin/shortcuts", ["list"]).out.split(separator: "\n").map(String.init)
            }
        }
    }
    private func run(_ s: String) {
        guard running == nil else { return }
        running = s
        Task { @MainActor in
            let r = await Shell.run("/usr/bin/shortcuts", ["run", s])
            running = nil
            if r.code != 0 {
                Islands.shared.active?.flash("Didn’t work")
                NSSound.beep()
            }
        }
    }
}
