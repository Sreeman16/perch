import SwiftUI

struct PointerPage: View {
    @AppStorage("scrollReach") private var reach = 3.0
    @AppStorage("scrollEase") private var ease = 0.14
    @AppStorage("smoothScroll") private var smooth = false
    @ObservedObject private var plain = Pointer.plain
    var body: some View {
        Section {
            Switch("Ring around the pointer", "halo", false) { Follow.shared.update() }
            Switch("Trail behind the pointer", "trail", false, "Rests in Low Power Mode.") { Follow.shared.update() }
            Switch("Ring on each click", "ripples", false, "Handy when presenting.") { Ripples.shared.update() }
            Switch("Spotlight the pointer with ⌃⌥P", "spotlight", false, "Darkens the rest of the screen. Esc turns it off.") {
                HotKeys.update()
            }
            Switch("Hide the pointer while it rests", "hidePointer", false, "After 4 seconds, until you move it.") {
                Follow.shared.update()
            }
        }
        Section("Mouse wheel") {
            Switch("Smooth scrolling", "smoothScroll", false, "Needs Accessibility. Trackpads aren’t changed.") { Pointer.shared.update() }
            if smooth {
                Picker("Distance", selection: $reach) {
                    Text("Short").tag(1.8)
                    Text("Normal").tag(3.0)
                    Text("Long").tag(5.0)
                }.onChange(of: reach) { Pointer.shared.update() }
                Picker("Softness", selection: $ease) {
                    Text("Crisp").tag(0.24)
                    Text("Normal").tag(0.14)
                    Text("Soft").tag(0.08)
                }.onChange(of: ease) { Pointer.shared.update() }
                ForEach(plain.value, id: \.self) { b in
                    LabeledContent("Not in \(Blocker.name(b))") { Button("Remove") { plain.value.removeAll { $0 == b } } }
                }
                Button("Leave Out Apps…") { plain.value = Array(Set(plain.value + Blocker.pick())).sorted() }
            }
        }
    }
}
