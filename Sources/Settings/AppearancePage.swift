import SwiftUI

struct AppearancePage: View {
    @AppStorage("accent") private var accent = "Red"
    @AppStorage("panelWidth") private var width = 676.0
    @AppStorage("panelHeight") private var height = 300.0
    @AppStorage("pillSize") private var pill = 132.0
    @AppStorage("topOffset") private var offset = 0.0
    @AppStorage("pace") private var pace = 0.36
    @AppStorage("closeDelay") private var close = 0.45
    @AppStorage("hoverDelay") private var hover = 0.18
    @AppStorage("popupTime") private var popup = 1.0
    @AppStorage("beside") private var beside = "none"
    @AppStorage("openOnHover") private var openOnHover = false
    @State private var tick = 0
    private var look: () -> Void { { Islands.shared.rebuild() } }
    var body: some View {
        Section("Color and text") {
            LabeledContent("Color") {
                HStack(spacing: 8) {
                    ForEach(Look.accents, id: \.name) { a in
                        Button {
                            accent = a.name
                            Islands.shared.rebuild()
                            Follow.shared.update()
                        } label: {
                            Circle().fill(a.color).frame(width: 20, height: 20).overlay {
                                if accent == a.name {
                                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                }
                            }
                        }.buttonStyle(.plain).accessibilityLabel(a.name).accessibilityAddTraits(accent == a.name ? .isSelected : [])
                    }
                }
            }
            Switch("Black and white", "mono", false, then: look)
            Switch("Rounded letters", "rounded", false, then: look)
            Switch("Glass panel", "glass", false, "Shows a blur of what’s behind it. The top stays black.", then: look)
            Switch("Glass widgets", "glassWidgets", false)
        }
        Section("Size") {
            Picker("Panel width", selection: $width) {
                Text("Normal").tag(676.0)
                Text("Wide").tag(780.0)
                Text("Widest").tag(900.0)
            }.onChange(of: width) { look() }
            Picker("Panel height", selection: $height) {
                Text("Normal").tag(300.0)
                Text("Tall").tag(360.0)
                Text("Tallest").tag(440.0)
            }.onChange(of: height) { look() }
            Picker("Pill on displays without a notch", selection: $pill) {
                Text("Small").tag(104.0)
                Text("Normal").tag(132.0)
                Text("Large").tag(170.0)
            }.onChange(of: pill) { look() }
            LabeledContent("Move the pill down") { Stepper("\(Int(offset)) points", value: $offset, in: 0...40, step: 2) }.onChange(
                of: offset
            ) { look() }
        }
        Section("Beside the notch") {
            Picker("When nothing else is happening", selection: $beside) { ForEach(Beside.choices, id: \.0) { Text($0.1).tag($0.0) } }
                .onChange(of: beside) { look() }
        }
        Section("Tabs and buttons") {
            ForEach(0..<5, id: \.self) { i in
                Picker(
                    "Tab \(i + 2)",
                    selection: Binding(
                        get: { Prefs.d.string(forKey: "tab\(i)") ?? Tab.usual[i].rawValue },
                        set: {
                            Prefs.d.set($0, forKey: "tab\(i)")
                            tick += 1
                            Islands.shared.rebuild()
                        })
                ) {
                    Text("None").tag("")
                    ForEach(Tab.allCases.filter { $0 != .home && $0 != .tools }.sorted { $0.label < $1.label }, id: \.self) {
                        Text($0.label).tag($0.rawValue)
                    }
                }
            }
            Switch("Show the open tab’s name", "tabName", true, then: look)
            Switch("Screenshot button", "header-shot", true, then: look)
            Switch("Keep awake button", "header-awake", true, then: look)
            Switch("Microphone button", "header-mic", true, then: look)
            Switch("Search button", "header-search", true, then: look)
            Switch("Lock button", "header-lock", true, then: look)
        }
        Section("Movement") {
            Picker("Animation", selection: $pace) {
                Text("Quick").tag(0.24)
                Text("Normal").tag(0.36)
                Text("Relaxed").tag(0.55)
            }
            Picker("Close after the pointer leaves", selection: $close) {
                Text("Right away").tag(0.15)
                Text("Normal").tag(0.45)
                Text("After 1 second").tag(1.0)
                Text("After 2 seconds").tag(2.0)
            }
            if openOnHover {
                Picker("Open after pointing for", selection: $hover) {
                    Text("A moment").tag(0.08)
                    Text("Normal").tag(0.18)
                    Text("Half a second").tag(0.5)
                }
            }
            Switch("Tap the trackpad when it opens", "haptics", false)
        }
        Section("Messages in the notch") {
            Picker("Stay for", selection: $popup) {
                Text("Less time").tag(0.6)
                Text("Normal").tag(1.0)
                Text("Longer").tag(1.8)
            }
            Switch("Show them on every display", "popupEverywhere", false, "Otherwise only on the display with the pointer.")
            Switch("Show over full-screen apps", "overFullScreen", false, then: look)
        }
    }
}
