import SwiftUI

struct ShortcutsTab: View {
    @State private var list: [String]?
    @State private var running: String?
    var body: some View {
        Group {
            if let l = list {
                if l.isEmpty {
                    Empty(
                        symbol: "square.2.layers.3d", title: "No shortcuts yet",
                        detail: "Make one in Apple’s Shortcuts app and run it from here.", button: "Open Shortcuts"
                    ) { NSWorkspace.shared.open(URL(string: "shortcuts://")!) }
                } else {
                    Rows {
                        ForEach(l, id: \.self) { s in
                            Row(action: { run(s) }) {
                                Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(Look.dim)
                                Text(s).lineLimit(1)
                                Spacer()
                                if running == s { ProgressView().controlSize(.small) }
                            }
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task { list = await Shell.run("/usr/bin/shortcuts", ["list"]).out.split(separator: "\n").map(String.init) }
    }
    private func run(_ s: String) {
        guard running == nil else { return }
        running = s
        Task { @MainActor in
            let r = await Shell.run("/usr/bin/shortcuts", ["run", s])
            running = nil
            Islands.shared.show(
                Toast(
                    symbol: r.code == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", title: s,
                    detail: r.code == 0 ? "Finished" : "Didn’t finish", color: r.code == 0 ? .green : .orange))
        }
    }
}
