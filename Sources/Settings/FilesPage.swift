import SwiftUI

struct FilesPage: View {
    @ObservedObject private var folders = FolderRules.shared
    var body: some View {
        Section {
            Switch(
                "Shake while dragging to open Files beside the pointer", "shake", true,
                Shelf.holdallShakes
                    ? "Another app that opens on a shake is running, so only that one opens. To use Files instead, turn off the shake there."
                    : "Works with files, links, text and pictures from any app."
            ) { Shelf.shared.update() }
            Switch(
                "Keep files here after quitting", "keepFiles", true,
                "Only where they are is remembered. The files stay where you keep them.")
        }
        Section("Fill Files from a folder") {
            ForEach(folders.rules.value) { r in
                LabeledContent(FileManager.default.displayName(atPath: r.path)) {
                    Picker(
                        "Which files",
                        selection: Binding(
                            get: { r.kind },
                            set: { k in
                                if let i = folders.rules.value.firstIndex(where: { $0.id == r.id }) {
                                    folders.rules.value[i].kind = k
                                    folders.objectWillChange.send()
                                }
                            })
                    ) { ForEach(FolderRule.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize()
                    Button("Remove") { folders.remove(r) }
                }
            }
            Button("Add Folder…") { folders.add() }
        }
    }
}
