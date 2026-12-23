import SwiftUI

struct ControlsPage: View {
    @AppStorage("knock") private var knock = false
    @AppStorage("knockLevel") private var level = 1
    @AppStorage("knockKey") private var key = 0
    @AppStorage("deed1") private var one = Deed.none.rawValue
    @AppStorage("deed2") private var two = Deed.play.rawValue
    @AppStorage("deed3") private var three = Deed.mic.rawValue
    @AppStorage("lensZoom") private var zoom = 3.0
    var body: some View {
        Section("Knock") {
            if Knock.Reader.present {
                Switch(
                    "Knock on the Mac", "knock", false, "Knock beside the trackpad. Uses the motion sensor inside, and a little battery."
                ) { Knock.shared.update() }
                if knock {
                    Picker("Sensitivity", selection: $level) {
                        Text("Firm knocks").tag(0)
                        Text("Normal").tag(1)
                        Text("Light knocks").tag(2)
                    }.onChange(of: level) { Knock.shared.update() }
                }
            }
            Picker(selection: $key) {
                ForEach(Knock.keys, id: \.code) { Text($0.name).tag($0.code) }
            } label: {
                Text("Or tap a key on its own")
                Text("Needs Accessibility.")
            }.onChange(of: key) {
                Knock.shared.update()
                Keys.shared.update()
            }
            if knock || key != 0 {
                deed("Once", $one)
                deed("Twice", $two)
                deed("Three times", $three)
            }
        }
        Section("Trackpad") {
            if Edges.supported {
                Switch(
                    "Slide along the edges", "edgeSliders", false,
                    "One finger up or down the right edge for volume, the left edge for brightness."
                ) { Edges.shared.update() }
            }
        }
        Section("Magnifier") {
            Switch("Open with ⌃⌥M", "lens", true, "Follows the pointer. Esc closes it. Needs Screen Recording.") { HotKeys.update() }
            Picker("Enlarge", selection: $zoom) { ForEach([2.0, 3, 4, 6, 8], id: \.self) { Text("\(Int($0)) times").tag($0) } }
        }
        Section("Displays") {
            LabeledContent {
                Button("Open") {
                    Islands.shared.active?.open(.displays)
                    Islands.shared.active?.island.pinned = true
                }
            } label: {
                Text("Extra brightness and dimming")
                Text("Brighter than usual on displays that can, or darker than the lowest setting.")
            }
        }
    }
    private func deed(_ t: String, _ b: Binding<String>) -> some View {
        Picker(t, selection: b) { ForEach(Deed.allCases) { Text($0.label).tag($0.rawValue) } }
    }
}
